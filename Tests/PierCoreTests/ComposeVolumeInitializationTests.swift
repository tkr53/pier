import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("Compose: 新しい名前付きボリュームの初期化")
struct ComposeVolumeInitializationTests {
    /// 作られたコンテナの設定と削除を覚え、初期化用のコンテナが何をしたかを後から確かめる。
    actor RecordingRuntime: ContainerRuntime {
        let inner = InMemoryContainerRuntime()
        private(set) var createdSpecs: [ContainerSpec] = []
        private(set) var deletedIDs: [String] = []
        private(set) var execs: [(id: String, command: [String])] = []
        var execResult = ExecResult(exitCode: 0)
        var createError: (any Error)?

        func failExec(with result: ExecResult) { execResult = result }
        func failCreate(of idSuffix: String, with error: any Error) { createError = error; failingSuffix = idSuffix }
        private var failingSuffix: String?

        func list() async throws -> [ContainerSummary] { try await inner.list() }
        func create(_ spec: ContainerSpec) async throws {
            if let createError, let failingSuffix, spec.id.hasSuffix(failingSuffix) { throw createError }
            createdSpecs.append(spec)
            try await inner.create(spec)
        }
        func start(id: String) async throws { try await inner.start(id: id) }
        func stop(id: String) async throws { try await inner.stop(id: id) }
        func delete(id: String) async throws {
            deletedIDs.append(id)
            try await inner.delete(id: id)
        }
        func logs(id: String, tailLines: Int) async throws -> [String] { try await inner.logs(id: id, tailLines: tailLines) }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
            execs.append((id, command))
            return execResult
        }
        func writeFile(id: String, path: String, contents: Data) async throws { try await inner.writeFile(id: id, path: path, contents: contents) }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { try await inner.readFile(id: id, path: path, maxBytes: maxBytes) }
        func stats(id: String) async throws -> ContainerMetrics { try await inner.stats(id: id) }
    }

    actor EventRecorder {
        private(set) var events: [ComposeEvent] = []
        func record(_ event: ComposeEvent) { events.append(event) }
    }

    private var lokiProject: ComposeProject {
        var loki = ComposeService(image: "grafana/loki:3.4.0")
        loki.volumes = [ComposeVolume(source: .named("data"), target: "/loki")]
        return ComposeProject(services: ["loki": loki])
    }

    @Test("まだないボリュームは作ってから、サービスのイメージを root で動かす使い捨てコンテナで中身と所有者をイメージからコピーする")
    func initializesNewVolumeFromImage() async throws {
        let runtime = RecordingRuntime()
        let resources = InMemoryResourceRuntime()
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(lokiProject, projectName: "logs") { await recorder.record($0) }

        #expect(await resources.listVolumes().map(\.name) == ["logs_data"])
        let helper = try #require(await runtime.createdSpecs.first)
        #expect(helper.image == "grafana/loki:3.4.0")
        #expect(helper.user == "0")
        #expect(!helper.isNetworkEnabled)
        #expect(helper.volumes == [VolumeMount(source: .named("logs_data"), target: "/pier-volume-0")])
        let exec = try #require(await runtime.execs.first)
        #expect(exec.id == helper.id)
        #expect(exec.command.last == "/loki")
        #expect(exec.command.contains("/pier-volume-0"))
        #expect(await runtime.deletedIDs == [helper.id])
        #expect(await runtime.createdSpecs.last?.id == "logs-loki")
        #expect(await recorder.events.contains(.volumeInitialized(volume: "logs_data")))
    }

    @Test("新しいボリュームの空の lost+found を消し、Docker と同じく空のボリュームにする（postgres の initdb が空でないと失敗するため）")
    func removesEmptyLostAndFound() async throws {
        let runtime = RecordingRuntime()

        try await ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime()).up(lokiProject, projectName: "logs")

        let script = try #require(await runtime.execs.first?.command.dropFirst(2).first)
        #expect(script.hasPrefix(#"rmdir "$1"/lost+found"#))
    }

    @Test("すでにあるボリュームには触らない")
    func leavesExistingVolumeAlone() async throws {
        let runtime = RecordingRuntime()
        let resources = InMemoryResourceRuntime()
        try await resources.createVolume(name: "logs_data", labels: [:])

        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(lokiProject, projectName: "logs")

        #expect(await runtime.createdSpecs.map(\.id) == ["logs-loki"])
        #expect(await runtime.execs.isEmpty)
    }

    @Test("初期化に失敗しても起動は続け、警告のイベントを出す")
    func warnsWhenInitializationFails() async throws {
        let runtime = RecordingRuntime()
        await runtime.failExec(with: ExecResult(exitCode: 1, stderr: "cp: permission denied"))
        let resources = InMemoryResourceRuntime()
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(lokiProject, projectName: "logs") { await recorder.record($0) }

        #expect(await recorder.events.contains(.volumeInitializationFailed(volume: "logs_data", reason: "cp: permission denied")))
        #expect(await runtime.inner.list().map(\.id) == ["logs-loki"])
    }

    @Test("シェルのないイメージで使い捨てコンテナを作れなくても、起動は続けて警告する")
    func warnsWhenHelperCannotBeCreated() async throws {
        struct NoShell: Error, CustomStringConvertible { var description: String { "no /bin/sh" } }
        let runtime = RecordingRuntime()
        await runtime.failCreate(of: "-volume-init", with: NoShell())
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime()).up(lokiProject, projectName: "logs") { await recorder.record($0) }

        #expect(await recorder.events.contains(.volumeInitializationFailed(volume: "logs_data", reason: "no /bin/sh")))
        #expect(await runtime.inner.list().map(\.id) == ["logs-loki"])
    }

    @Test("ボリュームを扱えないとき（resources なし）はこれまでどおり初期化しない")
    func skipsWithoutResourceRuntime() async throws {
        let runtime = RecordingRuntime()

        try await ComposeOrchestrator(runtime: runtime).up(lokiProject, projectName: "logs")

        #expect(await runtime.createdSpecs.map(\.id) == ["logs-loki"])
    }
}
