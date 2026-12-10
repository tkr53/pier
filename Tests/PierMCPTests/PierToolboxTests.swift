import Foundation
import MCP
import PierCore
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("PierToolbox")
struct PierToolboxTests {
    private let shopYAML = """
    services:
      web:
        image: nginx
        depends_on: [db]
      db:
        image: postgres
    """

    private func text(of result: CallTool.Result) -> String {
        result.content.compactMap {
            if case .text(let text, _, _) = $0 { return text }
            return nil
        }.joined(separator: "\n")
    }

    @Test("ツール一覧は破壊的操作と読み取り専用操作をアノテーションで区別する")
    func toolsDeclareSafetyAnnotations() {
        let tools = Dictionary(uniqueKeysWithValues: PierToolbox(runtime: InMemoryContainerRuntime()).tools.map { ($0.name, $0) })

        #expect(Set(tools.keys) == [
            "list_containers", "compose_up", "compose_ps", "compose_down", "container_logs", "list_volumes", "list_networks",
            "sandbox_create", "sandbox_list", "sandbox_exec", "sandbox_write_file", "sandbox_read_file", "sandbox_destroy",
        ])
        #expect(tools["sandbox_destroy"]?.annotations.destructiveHint == true)
        #expect(tools["sandbox_read_file"]?.annotations.readOnlyHint == true)
        #expect(tools["list_containers"]?.annotations.readOnlyHint == true)
        #expect(tools["compose_ps"]?.annotations.readOnlyHint == true)
        #expect(tools["container_logs"]?.annotations.readOnlyHint == true)
        #expect(tools["compose_down"]?.annotations.destructiveHint == true)
        #expect(tools["compose_up"]?.annotations.idempotentHint == true)
    }

    @Test("compose_upはインラインのYAMLでサービスを起動し、発生した操作を構造化して返す")
    func composeUpWithInlineYAML() async throws {
        let runtime = InMemoryContainerRuntime()
        let toolbox = PierToolbox(runtime: runtime)

        let result = await toolbox.call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_yaml": .string(shopYAML),
        ])

        #expect(result.isError != true)
        #expect(try await runtime.list().map(\.status) == [.running, .running])
        let events = result.structuredContent?.objectValue?["events"]?.arrayValue ?? []
        #expect(events.count == 4)
    }

    @Test("compose_psはサービス名と状態を返す")
    func composePsReturnsServices() async throws {
        let toolbox = PierToolbox(runtime: InMemoryContainerRuntime())
        _ = await toolbox.call(name: "compose_up", arguments: ["project": .string("shop"), "compose_yaml": .string(shopYAML)])

        let result = await toolbox.call(name: "compose_ps", arguments: ["project": .string("shop")])

        let containers = result.structuredContent?.objectValue?["containers"]?.arrayValue ?? []
        let services = containers.compactMap { $0.objectValue?["service"]?.stringValue }
        #expect(services == ["db", "web"])
        #expect(text(of: result).contains("shop-web"))
    }

    @Test("compose_downはプロジェクトのコンテナを削除する")
    func composeDownRemovesProject() async throws {
        let runtime = InMemoryContainerRuntime()
        let toolbox = PierToolbox(runtime: runtime)
        _ = await toolbox.call(name: "compose_up", arguments: ["project": .string("shop"), "compose_yaml": .string(shopYAML)])

        let result = await toolbox.call(name: "compose_down", arguments: ["project": .string("shop")])

        #expect(result.isError != true)
        #expect(try await runtime.list().isEmpty)
    }

    @Test("container_logsは末尾の指定行数を返す")
    func containerLogsReturnsTail() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "app", image: "alpine", labels: [ComposeLabel.project: "demo"]))
        for number in 1...5 { await runtime.appendLog(id: "app", line: "line \(number)") }

        let result = await PierToolbox(runtime: runtime).call(name: "container_logs", arguments: [
            "id": .string("app"),
            "tail": .int(2),
        ])

        #expect(text(of: result) == "line 4\nline 5")
    }

    @Test("必須引数がなければ、どの引数が足りないかをエラーで返す")
    func reportsMissingArgument() async {
        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_ps", arguments: [:])

        #expect(result.isError == true)
        #expect(text(of: result).contains("project"))
    }

    @Test("container_logsのtailが1未満ならクラッシュせずエラーで返す", arguments: [0, -1])
    func rejectsNonPositiveTail(tail: Int) async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "app", image: "alpine"))

        let result = await PierToolbox(runtime: runtime).call(name: "container_logs", arguments: [
            "id": .string("app"),
            "tail": .int(tail),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("tail"))
    }

    @Test("container_logsのtailは上限に丸める")
    func clampsLargeTail() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "app", image: "alpine", labels: [ComposeLabel.project: "demo"]))
        for number in 1...(PierToolbox.maxLogTailLines + 5) { await runtime.appendLog(id: "app", line: "\(number)") }

        let result = await PierToolbox(runtime: runtime).call(name: "container_logs", arguments: [
            "id": .string("app"),
            "tail": .int(Int.max),
        ])

        #expect(text(of: result).split(separator: "\n").count == PierToolbox.maxLogTailLines)
    }

    @Test("compose_fileはYAML拡張子以外を読まない")
    func rejectsComposeFileWithoutYAMLExtension() async {
        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_file": .string("/etc/hosts"),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains(".yaml"))
        #expect(!text(of: result).contains("localhost"))
    }

    @Test("compose_fileのYAML構文エラーでもファイル本文をエラーに含めない")
    func doesNotLeakFileContentOnSyntaxError() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString).yaml")
        try "x: \"SECRET-123\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_file": .string(url.path),
        ])

        #expect(result.isError == true)
        #expect(!text(of: result).contains("SECRET-123"))
    }

    @Test("compose_fileは通常ファイル以外を読まない")
    func rejectsNonRegularComposeFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString).yaml")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_file": .string(directory.path),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("regular file"))
    }

    @Test("compose_fileが名前付きパイプでもハングせずに拒否する", .timeLimit(.minutes(1)))
    func rejectsNamedPipeWithoutHanging() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString).yaml").path
        #expect(mkfifo(path, 0o600) == 0)
        defer { unlink(path) }

        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_file": .string(path),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("regular file"))
    }

    @Test("Composeの不備はサービス名つきのエラーで返し、エージェントが修正できるようにする")
    func reportsComposeProblemWithServiceName() async {
        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_yaml": .string("services:\n  app:\n    build: .\n"),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("app"))
        #expect(text(of: result).contains("image"))
    }

    @Test("エージェントは既存のネットワーク（external）にはつなげず、何も作らない")
    func rejectsExternalNetworkForAgents() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        try await resources.createNetwork(name: "team-net", subnet: nil, isInternal: false, labels: [:])
        let yaml = """
            services:
              app:
                image: alpine
                networks: [shared]
            networks:
              shared:
                external: true
                name: team-net
            """

        let result = await PierToolbox(runtime: runtime, resources: resources).call(name: "compose_up", arguments: [
            "project": .string("shop"),
            "compose_yaml": .string(yaml),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("team-net"))
        #expect(await runtime.list().isEmpty)
    }

    @Test("未知のツール名はエラーで返す")
    func reportsUnknownTool() async {
        let result = await PierToolbox(runtime: InMemoryContainerRuntime()).call(name: "rm_rf", arguments: nil)

        #expect(result.isError == true)
        #expect(text(of: result).contains("rm_rf"))
    }
}
