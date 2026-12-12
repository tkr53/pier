import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("RestartSupervisor")
struct RestartSupervisorTests {
    actor MemoryLog: ActivityLog {
        private(set) var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)
        func now() -> Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    /// 起動の記録がないコンテナは履歴を確かめられないので起動し直さない。各テストでは up で起動した記録を残しておく。
    private func makeStartedLog(_ ids: String...) async -> MemoryLog {
        let log = MemoryLog()
        for id in ids { await log.append(ActivityEvent(actor: .cli, action: .start, target: id)) }
        return log
    }

    private func makeContainer(_ id: String, restart: ComposeRestartPolicy, in runtime: InMemoryContainerRuntime) async throws {
        try await runtime.create(ContainerSpec(id: id, image: "nginx", labels: [
            ComposeLabel.project: "shop", ComposeLabel.service: id, ComposeLabel.restart: restart.labelValue,
        ]))
    }

    @Test("upは restart をラベルに残す")
    func upLabelsRestartPolicy() async throws {
        let runtime = InMemoryContainerRuntime()
        var api = ComposeService(image: "nginx")
        api.restart = .onFailure(maxRetries: 2)

        try await ComposeOrchestrator(runtime: runtime).up(ComposeProject(services: ["api": api]), projectName: "shop")

        #expect(await runtime.spec(for: "shop-api")?.labels[ComposeLabel.restart] == "on-failure:2")
    }

    @Test("止まったコンテナを restart の指定どおりに起動し、no は起動しない")
    func restartsAccordingToPolicy() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .unlessStopped, in: runtime)
        try await makeContainer("job", restart: .no, in: runtime)
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: await makeStartedLog("api", "job"), now: TestClock().now)

        let restarted = try await supervisor.restartExited()

        #expect(restarted == ["api"])
        #expect(try await runtime.list().first { $0.id == "api" }?.status == .running)
        #expect(try await runtime.list().first { $0.id == "job" }?.status == .stopped)
    }

    @Test("Pier 経由で手動停止したコンテナは起動しない")
    func skipsManuallyStopped() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)
        let log = MemoryLog()
        await log.append(ActivityEvent(actor: .cli, action: .start, target: "api"))
        await log.append(ActivityEvent(actor: .gui, action: .stop, target: "api"))

        let restarted = try await RestartSupervisor(runtime: runtime, activityLog: log, now: TestClock().now).restartExited()

        #expect(restarted.isEmpty)
    }

    @Test("すぐ止まるコンテナは間隔を倍々に空けて起動し直す")
    func backsOffBetweenRestarts() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)
        let clock = TestClock()
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: await makeStartedLog("api"), now: clock.now)

        #expect(try await supervisor.restartExited() == ["api"])
        try await runtime.stop(id: "api")
        #expect(try await supervisor.restartExited().isEmpty)
        clock.advance(1.5)
        #expect(try await supervisor.restartExited() == ["api"])
        try await runtime.stop(id: "api")
        clock.advance(1.5)
        #expect(try await supervisor.restartExited().isEmpty)
        clock.advance(1)
        #expect(try await supervisor.restartExited() == ["api"])
    }

    @Test("on-failure は指定回数まで起動し直したらやめる")
    func onFailureStopsAfterMaxRetries() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .onFailure(maxRetries: 1), in: runtime)
        let clock = TestClock()
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: await makeStartedLog("api"), now: clock.now)

        #expect(try await supervisor.restartExited() == ["api"])
        try await runtime.stop(id: "api")
        clock.advance(120)
        #expect(try await supervisor.restartExited().isEmpty)
    }

    @Test("しばらく動き続けたら再起動の回数と間隔をリセットする")
    func resetsAfterStableRun() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .onFailure(maxRetries: 1), in: runtime)
        let clock = TestClock()
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: await makeStartedLog("api"), now: clock.now)

        #expect(try await supervisor.restartExited() == ["api"])
        clock.advance(RestartSupervisor.stableRunTime + 1)
        #expect(try await supervisor.restartExited().isEmpty)
        try await runtime.stop(id: "api")
        // on-failure は止まった直後には終了コードの返事を待つ
        #expect(try await supervisor.restartExited().isEmpty)
        clock.advance(RestartSupervisor.exitCodeGracePeriod + 1)
        #expect(try await supervisor.restartExited() == ["api"])
    }

    @Test("作っただけでまだ起動していないコンテナは、up が起動するところなので起動しない")
    func skipsCreatedButNotStarted() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)
        let log = MemoryLog()
        await log.append(ActivityEvent(actor: .cli, action: .create, target: "api"))

        let restarted = try await RestartSupervisor(runtime: runtime, activityLog: log, now: TestClock().now).restartExited()

        #expect(restarted.isEmpty)
    }

    @Test("作った記録が最後でも、動いているのを見ていたコンテナは止まれば起動し直す")
    func restartsObservedContainerWithOnlyCreateRecord() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)
        let log = MemoryLog()
        await log.append(ActivityEvent(actor: .cli, action: .create, target: "api"))
        try await runtime.start(id: "api")
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: log, now: TestClock().now)
        #expect(try await supervisor.restartExited().isEmpty)

        try await runtime.stop(id: "api")

        #expect(try await supervisor.restartExited() == ["api"])
    }

    @Test("起動の記録がなく、動いているところも見ていないコンテナは起動し直さない")
    func skipsContainersWithUnknownHistory() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)

        let restarted = try await RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: TestClock().now).restartExited()

        #expect(restarted.isEmpty)
    }

    @Test("動いているのを見たコンテナは、記録がなくても止まれば起動し直す")
    func restartsObservedContainersWithoutLog() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeContainer("api", restart: .always, in: runtime)
        try await runtime.start(id: "api")
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: TestClock().now)
        #expect(try await supervisor.restartExited().isEmpty)

        try await runtime.stop(id: "api")

        #expect(try await supervisor.restartExited() == ["api"])
    }

    actor FailingStartRuntime: ContainerRuntime {
        let inner = InMemoryContainerRuntime()
        private(set) var startCount = 0
        struct StartFailed: Error {}
        func list() async throws -> [ContainerSummary] { try await inner.list() }
        func create(_ spec: ContainerSpec) async throws { try await inner.create(spec) }
        func start(id: String) async throws {
            startCount += 1
            throw StartFailed()
        }
        func stop(id: String) async throws { try await inner.stop(id: id) }
        func delete(id: String) async throws { try await inner.delete(id: id) }
        func logs(id: String, tailLines: Int) async throws -> [String] { try await inner.logs(id: id, tailLines: tailLines) }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult { try await inner.exec(id: id, command: command, timeout: timeout) }
        func writeFile(id: String, path: String, contents: Data) async throws { try await inner.writeFile(id: id, path: path, contents: contents) }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { try await inner.readFile(id: id, path: path, maxBytes: maxBytes) }
        func stats(id: String) async throws -> ContainerMetrics { try await inner.stats(id: id) }
    }

    @Test("起動に失敗しても回数と待ち時間に数える")
    func failedStartsCountTowardBackoff() async throws {
        let runtime = FailingStartRuntime()
        try await runtime.create(ContainerSpec(id: "api", image: "nginx", labels: [ComposeLabel.project: "shop", ComposeLabel.restart: "always"]))
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: await makeStartedLog("api"), now: TestClock().now)

        await #expect(throws: FailingStartRuntime.StartFailed.self) { try await supervisor.restartExited() }
        _ = try? await supervisor.restartExited()

        #expect(await runtime.startCount == 1)
    }

    @Test("起動し直した後に /etc/hosts を書けなければ、失敗を操作ログに残し、再起動そのものは成功として返す")
    func recordsHostsUpdateFailureAfterRestart() async throws {
        struct CopyFailed: Error, CustomStringConvertible { var description: String { "copy failed" } }
        let runtime = ComposeHostsTests.FailingHostsWriteRuntime(failingID: "api", writeError: CopyFailed())
        try await runtime.create(ContainerSpec(id: "api", image: "nginx", labels: [
            ComposeLabel.project: "shop", ComposeLabel.service: "api", ComposeLabel.restart: "always",
        ]))
        let log = await makeStartedLog("api")
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: log, now: TestClock().now)

        let restarted = try await supervisor.restartExited()

        #expect(restarted == ["api"])
        let failures = await log.events.filter { $0.action == .updateHosts }
        #expect(failures.map(\.target) == ["api"])
        #expect(failures.first?.isSuccess == false)
        #expect(failures.first?.errorMessage == "copy failed")
    }
}
