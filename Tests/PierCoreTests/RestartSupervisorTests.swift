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
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: TestClock().now)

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
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: clock.now)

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
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: clock.now)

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
        let supervisor = RestartSupervisor(runtime: runtime, activityLog: MemoryLog(), now: clock.now)

        #expect(try await supervisor.restartExited() == ["api"])
        clock.advance(RestartSupervisor.stableRunTime + 1)
        #expect(try await supervisor.restartExited().isEmpty)
        try await runtime.stop(id: "api")
        #expect(try await supervisor.restartExited() == ["api"])
    }
}
