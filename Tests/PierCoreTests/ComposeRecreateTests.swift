import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("ComposeOrchestrator: 設定変更による作り直し")
struct ComposeRecreateTests {
    actor RecordingBuilder: ImageBuilder {
        private(set) var tags: [String] = []
        func build(_ build: ComposeBuild, tag: String) async throws { tags.append(tag) }
    }

    actor EventLog {
        private(set) var events: [ComposeEvent] = []
        func append(_ event: ComposeEvent) { events.append(event) }
    }

    private func project(environment: [String: String]) -> ComposeProject {
        ComposeProject(services: ["api": ComposeService(image: "nginx", environment: environment)])
    }

    @Test("設定が変わった実行中のコンテナは止めて作り直し、新しい設定で起動する")
    func recreatesRunningContainerWhenConfigChanges() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(project(environment: ["MODE": "a"]), projectName: "shop")
        let operationCount = await runtime.operations.count
        let events = EventLog()

        try await orchestrator.up(project(environment: ["MODE": "b"]), projectName: "shop") { await events.append($0) }

        #expect(Array(await runtime.operations.dropFirst(operationCount)) == ["stop shop-api", "delete shop-api", "create shop-api", "start shop-api"])
        #expect(await events.events.contains(.recreated(service: "api", containerID: "shop-api")))
        #expect(try await runtime.list().first?.status == .running)
    }

    @Test("設定が同じなら作り直さない")
    func keepsContainerWhenConfigIsUnchanged() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(project(environment: ["MODE": "a"]), projectName: "shop")
        let operationCount = await runtime.operations.count

        try await orchestrator.up(project(environment: ["MODE": "a"]), projectName: "shop")

        #expect(await runtime.operations.count == operationCount)
    }

    @Test("止まっているコンテナは設定が変わっていれば、止めずに作り直して起動する")
    func recreatesStoppedContainerWhenConfigChanges() async throws {
        let runtime = RecordingRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(project(environment: ["MODE": "a"]), projectName: "shop")
        try await runtime.stop(id: "shop-api")
        let operationCount = await runtime.operations.count

        try await orchestrator.up(project(environment: ["MODE": "b"]), projectName: "shop")

        #expect(Array(await runtime.operations.dropFirst(operationCount)) == ["delete shop-api", "create shop-api", "start shop-api"])
    }

    @Test("ハッシュのない（以前の Pier で作った）コンテナは、変わったか分からないので作り直さない")
    func keepsContainerWithoutHash() async throws {
        let runtime = RecordingRuntime()
        try await runtime.create(ContainerSpec(id: "shop-api", image: "nginx", labels: [ComposeLabel.project: "shop", ComposeLabel.service: "api"]))
        try await runtime.start(id: "shop-api")
        let operationCount = await runtime.operations.count

        try await ComposeOrchestrator(runtime: runtime).up(project(environment: ["MODE": "b"]), projectName: "shop")

        #expect(await runtime.operations.count == operationCount)
    }

    @Test("build のあるサービスは作り直すときにビルドし直す")
    func rebuildsWhenRecreating() async throws {
        let runtime = RecordingRuntime()
        let builder = RecordingBuilder()
        let orchestrator = ComposeOrchestrator(runtime: runtime, builder: builder)
        var api = ComposeService(environment: ["MODE": "a"])
        api.build = ComposeBuild(context: "/work/api")
        try await orchestrator.up(ComposeProject(services: ["api": api]), projectName: "shop")

        api.environment = ["MODE": "b"]
        try await orchestrator.up(ComposeProject(services: ["api": api]), projectName: "shop")

        #expect(await builder.tags == ["shop-api:latest", "shop-api:latest"])
    }

    @Test("ハッシュは設定の並び順に左右されず、中身が変われば変わる")
    func configHashIsStable() {
        let first = ContainerSpec(id: "a", image: "nginx", environment: ["A": "1", "B": "2"], labels: ["x": "1", "y": "2"])
        let reordered = ContainerSpec(id: "a", image: "nginx", environment: ["B": "2", "A": "1"], labels: ["y": "2", "x": "1"])
        var changedVolume = first
        changedVolume.volumes = [VolumeMount(source: .named("data"), target: "/data")]

        #expect(ComposeOrchestrator.configHash(of: first) == ComposeOrchestrator.configHash(of: reordered))
        #expect(ComposeOrchestrator.configHash(of: first) != ComposeOrchestrator.configHash(of: changedVolume))
    }
}
