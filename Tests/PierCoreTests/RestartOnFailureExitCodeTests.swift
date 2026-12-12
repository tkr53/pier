import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("on-failure の終了コード")
struct RestartOnFailureExitCodeTests {
    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)
        func now() -> Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    actor MemoryLog: ActivityLog {
        private(set) var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    private struct Fixture {
        let runtime = InMemoryContainerRuntime()
        let clock = TestClock()
        let supervisor: RestartSupervisor

        init() async throws {
            let log = MemoryLog()
            await log.append(ActivityEvent(actor: .cli, action: .start, target: "job"))
            supervisor = RestartSupervisor(runtime: runtime, activityLog: log, now: clock.now)
            try await runtime.create(ContainerSpec(id: "job", image: "alpine", labels: [
                ComposeLabel.project: "shop", ComposeLabel.service: "job",
                ComposeLabel.restart: ComposeRestartPolicy.onFailure(maxRetries: nil).labelValue,
            ]))
            try await runtime.start(id: "job")
        }

        /// 終了待ちは別のタスクで返るので、Supervisor が受け取るまで待つ。
        func exit(with code: Int32) async throws {
            await runtime.setExitCode(code, for: "job")
            for _ in 0..<200 where await supervisor.knownExitCode(of: "job") == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await supervisor.knownExitCode(of: "job") == code)
        }

        func status() async throws -> ContainerStatus? {
            try await runtime.list().first { $0.id == "job" }?.status
        }
    }

    @Test("動いているのを見ていたコンテナが 0 で終われば、起動し直さない")
    func leavesSuccessfulExitStopped() async throws {
        let fixture = try await Fixture()
        try await fixture.supervisor.restartExited()
        try await fixture.exit(with: 0)
        fixture.clock.advance(60)

        #expect(try await fixture.supervisor.restartExited().isEmpty)
        #expect(try await fixture.status() == .stopped)
    }

    @Test("0 以外で終われば起動し直し、次の実行の終了コードでまた判断する")
    func restartsFailedExitAndWatchesTheNextRun() async throws {
        let fixture = try await Fixture()
        try await fixture.supervisor.restartExited()
        try await fixture.exit(with: 1)

        #expect(try await fixture.supervisor.restartExited() == ["job"])
        #expect(await fixture.supervisor.knownExitCode(of: "job") == nil)

        try await fixture.exit(with: 0)
        fixture.clock.advance(60)
        #expect(try await fixture.supervisor.restartExited().isEmpty)
    }

    @Test("止まったのに終了コードがまだ届いていなければ、少し待ってから失敗とみなして起動し直す")
    func waitsBrieflyForPendingExitCode() async throws {
        let fixture = try await Fixture()
        try await fixture.supervisor.restartExited()
        try await fixture.runtime.stop(id: "job")

        #expect(try await fixture.supervisor.restartExited().isEmpty)
        fixture.clock.advance(RestartSupervisor.exitCodeGracePeriod + 1)
        #expect(try await fixture.supervisor.restartExited() == ["job"])
    }
}
