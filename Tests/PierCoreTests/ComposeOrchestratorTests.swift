import Foundation
import Testing
import ComposeKit
import RuntimeKit
@testable import PierCore

/// 操作の呼び出し順を検証するため、InMemoryランタイムに記録機能を被せる。
actor RecordingRuntime: ContainerRuntime {
    private let inner = InMemoryContainerRuntime()
    private(set) var operations: [String] = []

    func list() async throws -> [ContainerSummary] { try await inner.list() }

    func create(_ spec: ContainerSpec) async throws {
        operations.append("create \(spec.id)")
        try await inner.create(spec)
    }

    func start(id: String) async throws {
        operations.append("start \(id)")
        try await inner.start(id: id)
    }

    func stop(id: String) async throws {
        operations.append("stop \(id)")
        try await inner.stop(id: id)
    }

    func delete(id: String) async throws {
        operations.append("delete \(id)")
        try await inner.delete(id: id)
    }

    func logs(id: String, tailLines: Int) async throws -> [String] {
        try await inner.logs(id: id, tailLines: tailLines)
    }

    func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
        try await inner.exec(id: id, command: command, timeout: timeout)
    }

    func writeFile(id: String, path: String, contents: Data) async throws {
        try await inner.writeFile(id: id, path: path, contents: contents)
    }

    func readFile(id: String, path: String, maxBytes: Int) async throws -> Data {
        try await inner.readFile(id: id, path: path, maxBytes: maxBytes)
    }

    func stats(id: String) async throws -> ContainerMetrics {
        try await inner.stats(id: id)
    }

    func index(of operation: String) -> Int? { operations.firstIndex(of: operation) }
}

@Suite("ComposeOrchestrator")
struct ComposeOrchestratorTests {
    private let webAndDatabase = try! ComposeParser.parse("""
    services:
      web:
        image: nginx
        ports: ["8080:80"]
        environment:
          MODE: prod
        depends_on: [db]
      db:
        image: postgres
    """)

    @Test("プロジェクト名をCompose仕様の文字種に正規化する")
    func normalizesProjectName() {
        #expect(ComposeOrchestrator.normalizeProjectName("My App.v2") == "myappv2")
        #expect(ComposeOrchestrator.normalizeProjectName("svc_one-two") == "svc_one-two")
    }

    @Test("upは依存先を先に起動し、ラベル付きで作成する")
    func upStartsDependenciesFirst() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)

        try await orchestrator.up(webAndDatabase, projectName: "shop")

        let databaseStarted = try #require(await runtime.index(of: "start shop-db"))
        let webCreated = try #require(await runtime.index(of: "create shop-web"))
        #expect(databaseStarted < webCreated)

        let web = try #require(try await runtime.list().first { $0.id == "shop-web" })
        #expect(web.status == .running)
        #expect(web.labels[ComposeLabel.project] == "shop")
        #expect(web.labels[ComposeLabel.service] == "web")
    }

    @Test("upは2回目に実行中のコンテナを作り直さない")
    func upIsIdempotent() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)

        try await orchestrator.up(webAndDatabase, projectName: "shop")
        let operationCountAfterFirstUp = await runtime.operations.count
        try await orchestrator.up(webAndDatabase, projectName: "shop")

        #expect(await runtime.operations.count == operationCountAfterFirstUp)
    }

    @Test("upは停止中のコンテナを作り直さずに起動する")
    func upRestartsStoppedContainer() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(webAndDatabase, projectName: "shop")
        try await runtime.stop(id: "shop-db")

        try await orchestrator.up(webAndDatabase, projectName: "shop")

        #expect(await runtime.operations.filter { $0 == "create shop-db" }.count == 1)
        #expect(try await runtime.list().allSatisfy { $0.status == .running })
    }

    @Test("imageもbuildもないサービスは起動前にエラーになる")
    func upRejectsServiceWithoutImage() async throws {
        let runtime = RecordingRuntime()
        let project = try ComposeParser.parse("""
        services:
          app:
            ports: ["8080:80"]
        """)

        await #expect(throws: ComposeError.missingImage(service: "app")) {
            try await ComposeOrchestrator(runtime: runtime).up(project, projectName: "shop")
        }
        #expect(await runtime.operations.isEmpty)
    }

    @Test("コンテナIDやラベルに使えない文字を含むサービス名は起動前にエラーになる", arguments: ["web app", "a=b", "x,y", "-p", ".hidden", ""])
    func upRejectsInvalidServiceName(serviceName: String) async throws {
        let runtime = RecordingRuntime()
        let project = ComposeProject(services: [serviceName: ComposeService(image: "nginx")])

        await #expect(throws: ComposeError.invalidServiceName(serviceName)) {
            try await ComposeOrchestrator(runtime: runtime).up(project, projectName: "shop")
        }
        #expect(await runtime.operations.isEmpty)
    }

    @Test("psとdownは指定したプロジェクトのコンテナだけを対象にする")
    func psAndDownAreScopedToProject() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(webAndDatabase, projectName: "shop")
        try await runtime.create(ContainerSpec(id: "unrelated", image: "alpine"))

        #expect(try await orchestrator.ps(projectName: "shop").map(\.id) == ["shop-db", "shop-web"])

        try await orchestrator.down(projectName: "shop")

        #expect(try await runtime.list().map(\.id) == ["unrelated"])
    }
}
