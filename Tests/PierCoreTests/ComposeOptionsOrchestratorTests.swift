import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("ComposeOrchestrator: command・volumes・停止順")
struct ComposeOptionsOrchestratorTests {
    @Test("commandとvolumesをコンテナの設定に渡し、名前付きボリュームはプロジェクト名を前に付ける")
    func passesCommandAndVolumes() async throws {
        let runtime = InMemoryContainerRuntime()
        var service = ComposeService(image: "python")
        service.command = ["python", "app.py"]
        service.volumes = [
            ComposeVolume(source: .hostPath("/work/src"), target: "/app", isReadOnly: true),
            ComposeVolume(source: .named("cache"), target: "/cache"),
            ComposeVolume(source: .anonymous, target: "/tmp/scratch"),
        ]

        try await ComposeOrchestrator(runtime: runtime).up(ComposeProject(services: ["web": service]), projectName: "shop")

        let spec = try #require(await runtime.spec(for: "shop-web"))
        #expect(spec.arguments == ["python", "app.py"])
        #expect(spec.volumes == [
            VolumeMount(source: .hostPath("/work/src"), target: "/app", isReadOnly: true),
            VolumeMount(source: .named("shop_cache"), target: "/cache"),
            VolumeMount(source: .anonymous, target: "/tmp/scratch"),
        ])
    }

    @Test("同じ名前付きボリュームを複数のサービスで使うと、起動前にエラーにする")
    func rejectsSharedNamedVolume() async throws {
        var store = ComposeService(image: "alpine")
        store.volumes = [ComposeVolume(source: .named("cache"), target: "/data")]
        var app = ComposeService(image: "alpine")
        app.volumes = [ComposeVolume(source: .named("cache"), target: "/cache")]
        let runtime = InMemoryContainerRuntime()

        await #expect(throws: ComposeError.sharedNamedVolume(volume: "cache", services: ["app", "store"])) {
            try await ComposeOrchestrator(runtime: runtime).up(ComposeProject(services: ["store": store, "app": app]), projectName: "p")
        }
        #expect(try await runtime.list().isEmpty)
    }

    @Test("相対パスのままのホストパスは起動前にエラーにする")
    func rejectsUnresolvedHostPath() async throws {
        var service = ComposeService(image: "alpine")
        service.volumes = [ComposeVolume(source: .hostPath("./data"), target: "/data")]

        await #expect(throws: ComposeError.relativeHostPath(service: "app", path: "./data")) {
            try await ComposeOrchestrator(runtime: InMemoryContainerRuntime())
                .up(ComposeProject(services: ["app": service]), projectName: "p")
        }
    }

    actor StopOrderRuntime: ContainerRuntime {
        let base = InMemoryContainerRuntime()
        private(set) var stoppedIDs: [String] = []

        func stop(id: String) async throws {
            stoppedIDs.append(id)
            try await base.stop(id: id)
        }

        func list() async throws -> [ContainerSummary] { try await base.list() }
        func create(_ spec: ContainerSpec) async throws { try await base.create(spec) }
        func start(id: String) async throws { try await base.start(id: id) }
        func delete(id: String) async throws { try await base.delete(id: id) }
        func logs(id: String, tailLines: Int) async throws -> [String] { try await base.logs(id: id, tailLines: tailLines) }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
            try await base.exec(id: id, command: command, timeout: timeout)
        }
        func writeFile(id: String, path: String, contents: Data) async throws { try await base.writeFile(id: id, path: path, contents: contents) }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { try await base.readFile(id: id, path: path, maxBytes: maxBytes) }
        func stats(id: String) async throws -> ContainerMetrics { try await base.stats(id: id) }
    }

    @Test("downは依存される側を後に止める（起動の逆順）")
    func downStopsInReverseDependencyOrder() async throws {
        let runtime = StopOrderRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        let project = ComposeProject(services: [
            "db": ComposeService(image: "postgres"),
            "api": ComposeService(image: "api", dependsOn: ["db"]),
            "web": ComposeService(image: "nginx", dependsOn: ["api"]),
        ])
        try await orchestrator.up(project, projectName: "shop")

        try await orchestrator.down(projectName: "shop")

        #expect(await runtime.stoppedIDs == ["shop-web", "shop-api", "shop-db"])
        #expect(try await runtime.list().isEmpty)
    }
}
