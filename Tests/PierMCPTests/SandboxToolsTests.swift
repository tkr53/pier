import Foundation
import MCP
import PierCore
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("Sandbox tools")
struct SandboxToolsTests {
    private func text(of result: CallTool.Result) -> String {
        result.content.compactMap {
            if case .text(let text, _, _) = $0 { return text }
            return nil
        }.joined(separator: "\n")
    }

    private func createSandbox(_ toolbox: PierToolbox, arguments: [String: Value] = [:]) async throws -> String {
        let result = await toolbox.call(name: "sandbox_create", arguments: arguments)
        return try #require(result.structuredContent?.objectValue?["id"]?.stringValue)
    }

    @Test("作成・書き込み・実行・読み出し・破棄を一通り行える")
    func runsFullSandboxLifecycle() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, command in ExecResult(exitCode: 0, stdout: "ran \(command.joined(separator: " "))\n") }
        let toolbox = PierToolbox(runtime: runtime)

        let id = try await createSandbox(toolbox)
        let write = await toolbox.call(name: "sandbox_write_file", arguments: [
            "id": .string(id), "path": .string("/work/main.py"), "content": .string("print('hi')"),
        ])
        let exec = await toolbox.call(name: "sandbox_exec", arguments: [
            "id": .string(id), "command": .array([.string("python3"), .string("/work/main.py")]),
        ])
        let read = await toolbox.call(name: "sandbox_read_file", arguments: ["id": .string(id), "path": .string("/work/main.py")])
        let destroy = await toolbox.call(name: "sandbox_destroy", arguments: ["id": .string(id)])

        #expect(write.isError != true)
        #expect(exec.structuredContent?.objectValue?["stdout"]?.stringValue == "ran python3 /work/main.py\n")
        #expect(text(of: read) == "print('hi')")
        #expect(destroy.isError != true)
        #expect(try await runtime.list().isEmpty)
    }

    @Test("sandbox_createはnetworkを指定したときだけネットワークを有効にする")
    func createRespectsNetworkFlag() async throws {
        let runtime = InMemoryContainerRuntime()
        let toolbox = PierToolbox(runtime: runtime, approver: AlwaysApprove())

        let offline = try await createSandbox(toolbox)
        let online = try await createSandbox(toolbox, arguments: ["network": .bool(true)])

        #expect(await runtime.spec(for: offline)?.isNetworkEnabled == false)
        #expect(await runtime.spec(for: online)?.isNetworkEnabled == true)
    }

    @Test("0以外の終了コードはツールのエラーではなく実行結果として返す")
    func nonZeroExitIsAResultNotAnError() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, _ in ExecResult(exitCode: 2, stderr: "No such file\n") }
        let toolbox = PierToolbox(runtime: runtime)
        let id = try await createSandbox(toolbox)

        let result = await toolbox.call(name: "sandbox_exec", arguments: ["id": .string(id), "command": .array([.string("ls"), .string("/nope")])])

        #expect(result.isError != true)
        #expect(result.structuredContent?.objectValue?["exit_code"]?.intValue == 2)
        #expect(text(of: result).contains("exit code 2"))
    }

    @Test("commandが文字列の配列でなければ、配列で渡すよう促すエラーを返す")
    func rejectsNonArrayCommand() async throws {
        let toolbox = PierToolbox(runtime: InMemoryContainerRuntime())
        let id = try await createSandbox(toolbox)

        let result = await toolbox.call(name: "sandbox_exec", arguments: ["id": .string(id), "command": .string("ls -la")])

        #expect(result.isError == true)
        #expect(text(of: result).contains("array"))
    }

    @Test("サンドボックス以外のコンテナへのexecは拒否し、sandbox_createを案内する")
    func refusesExecIntoNonSandbox() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-db", image: "postgres"))
        try await runtime.start(id: "shop-db")

        let result = await PierToolbox(runtime: runtime).call(name: "sandbox_exec", arguments: [
            "id": .string("shop-db"), "command": .array([.string("psql")]),
        ])

        #expect(result.isError == true)
        #expect(text(of: result).contains("sandbox_create"))
    }

    @Test("sandbox_listはサンドボックスとネットワーク設定を返す")
    func listsSandboxes() async throws {
        let toolbox = PierToolbox(runtime: InMemoryContainerRuntime(), approver: AlwaysApprove())
        let id = try await createSandbox(toolbox, arguments: ["network": .bool(true)])

        let result = await toolbox.call(name: "sandbox_list", arguments: nil)

        let sandboxes = result.structuredContent?.objectValue?["sandboxes"]?.arrayValue ?? []
        #expect(sandboxes.first?.objectValue?["id"]?.stringValue == id)
        #expect(sandboxes.first?.objectValue?["network"]?.boolValue == true)
    }
}

@Suite("Registry policy through tools")
struct RegistryPolicyToolTests {
    struct PrefixResolver: RegistryResolver {
        func registry(of image: String) -> String {
            image.contains("/") ? String(image.split(separator: "/")[0]) : "docker.io"
        }
    }

    @Test("compose_upとsandbox_createのどちらも許可外レジストリを拒否する")
    func bothCreationPathsAreGuarded() async throws {
        let base = InMemoryContainerRuntime()
        let toolbox = PierToolbox(runtime: RegistryPolicyRuntime(base: base, allowedRegistries: ["docker.io"], resolver: PrefixResolver()))

        let compose = await toolbox.call(name: "compose_up", arguments: [
            "project": .string("x"),
            "compose_yaml": .string("services:\n  leak:\n    image: evil.example/secret\n"),
        ])
        let sandbox = await toolbox.call(name: "sandbox_create", arguments: ["image": .string("evil.example/secret")])

        #expect(compose.isError == true)
        #expect(sandbox.isError == true)
        #expect(compose.content.description.contains("PIER_ALLOWED_REGISTRIES"))
        #expect(try await base.list().isEmpty)
    }
}

@Suite("Sandbox expiry through tools")
struct SandboxExpiryToolTests {
    @Test("ttl_minutesを期限に反映し、結果にexpires_atを含める")
    func passesTTL() async throws {
        let base = InMemoryContainerRuntime()
        let toolbox = PierToolbox(runtime: base)

        let result = await toolbox.call(name: "sandbox_create", arguments: ["ttl_minutes": .int(5)])

        #expect(result.isError != true)
        let expiresAt = try #require(try await base.list().first?.labels[SandboxLabel.expiresAt])
        let expiry = try Date(expiresAt, strategy: .iso8601)
        #expect(abs(expiry.timeIntervalSinceNow - 300) < 5)
        #expect(result.content.description.contains("destroyed automatically"))
    }
}

@Suite("Sandbox TTL bounds")
struct SandboxTTLBoundsTests {
    @Test("ttl_minutesが極端な値でも落ちずに上限・下限へ丸める", arguments: [Int.max, Int.min, 0])
    func clampsExtremeTTL(_ minutes: Int) async throws {
        let base = InMemoryContainerRuntime()

        let result = await PierToolbox(runtime: base).call(name: "sandbox_create", arguments: ["ttl_minutes": .int(minutes)])

        #expect(result.isError != true)
        let label = try #require(try await base.list().first?.labels[SandboxLabel.expiresAt])
        let remaining = try Date(label, strategy: .iso8601).timeIntervalSinceNow
        #expect(remaining > 50 && remaining <= TimeInterval(SandboxManager.maxTTL.components.seconds) + 5)
    }
}

/// ネットワーク有効のサンドボックスを扱うテストで、承認の手順そのものを対象にしないときに使う。
struct AlwaysApprove: ApprovalProvider {
    func decide(_ request: ApprovalRequest) async -> ApprovalDecision { .approved }
}
