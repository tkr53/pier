import Foundation
import PierCore
import RuntimeKit
import Testing
@testable import PierDashboard

@Suite("ContainerGroups")
struct ContainerGroupsTests {
    @Test("ラベルでComposeプロジェクト・サンドボックス・その他に分け、名前順に並べる")
    func groupsByLabels() {
        let containers = [
            ContainerSummary(id: "shop-web", image: "nginx", status: .running, labels: [ComposeLabel.project: "shop", ComposeLabel.service: "web"]),
            ContainerSummary(id: "sandbox-b", image: "alpine", status: .running, labels: [SandboxLabel.sandbox: "true"]),
            ContainerSummary(id: "blog-db", image: "postgres", status: .stopped, labels: [ComposeLabel.project: "blog"]),
            ContainerSummary(id: "shop-db", image: "postgres", status: .running, labels: [ComposeLabel.project: "shop"]),
            ContainerSummary(id: "manual", image: "redis", status: .running),
        ]

        let groups = ContainerGroups(containers)

        #expect(groups.projects.map(\.name) == ["blog", "shop"])
        #expect(groups.projects.last?.containers.map(\.id) == ["shop-db", "shop-web"])
        #expect(groups.sandboxes.map(\.id) == ["sandbox-b"])
        #expect(groups.others.map(\.id) == ["manual"])
        #expect(groups.runningCount == 4)
    }
}

@Suite("DashboardModel")
@MainActor
struct DashboardModelTests {
    actor MemoryLog: ActivityLog {
        var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    final class StepClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 0)
        func now() -> Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    private func makeRunning(_ id: String, in runtime: InMemoryContainerRuntime) async throws {
        try await runtime.create(ContainerSpec(id: id, image: "nginx"))
        try await runtime.start(id: id)
    }

    @Test("refreshでコンテナ一覧と操作ログ（新しい順）を読み込む")
    func refreshLoadsContainersAndActivity() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeRunning("web", in: runtime)
        let log = MemoryLog()
        await log.append(ActivityEvent(actor: .mcp, action: .create, target: "old"))
        await log.append(ActivityEvent(actor: .cli, action: .start, target: "new"))
        let model = DashboardModel(runtime: runtime, activityLog: log)

        await model.refresh()

        #expect(model.groups.others.map(\.id) == ["web"])
        #expect(model.activity.map(\.target) == ["new", "old"])
        #expect(model.lastError == nil)
    }

    @Test("実行中のコンテナだけメトリクスを積み、2回目からCPU使用率が出る")
    func refreshRecordsMetricsForRunningContainers() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeRunning("web", in: runtime)
        try await runtime.create(ContainerSpec(id: "idle", image: "nginx"))
        let clock = StepClock()
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog(), now: clock.now)

        await runtime.setMetrics(ContainerMetrics(cpuUsageMicroseconds: 0, memoryUsageBytes: 100), for: "web")
        await model.refresh()
        clock.advance(2)
        await runtime.setMetrics(ContainerMetrics(cpuUsageMicroseconds: 1_000_000, memoryUsageBytes: 200), for: "web")
        await model.refresh()

        let latest = try #require(model.histories["web"]?.latest)
        #expect(latest.cpuCores == 0.5)
        #expect(latest.memoryBytes == 200)
        #expect(model.histories["idle"] == nil)
    }

    @Test("消えたコンテナのメトリクス履歴は捨てる")
    func dropsHistoryOfRemovedContainers() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeRunning("web", in: runtime)
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())
        await model.refresh()

        try await runtime.stop(id: "web")
        try await runtime.delete(id: "web")
        await model.refresh()

        #expect(model.histories.isEmpty)
    }

    @Test("操作後は一覧を読み直す")
    func actionsRefreshAfterward() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeRunning("web", in: runtime)
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())
        await model.refresh()

        await model.stop(id: "web")
        #expect(model.groups.others.first?.status == .stopped)

        await model.start(id: "web")
        #expect(model.groups.others.first?.status == .running)

        await model.stop(id: "web")
        await model.delete(id: "web")
        #expect(model.groups.others.isEmpty)
    }

    @Test("失敗した操作はlastErrorで知らせ、次の成功で消える")
    func surfacesActionErrors() async throws {
        let runtime = InMemoryContainerRuntime()
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())

        await model.start(id: "ghost")
        #expect(model.lastError != nil)

        await model.refresh()
        #expect(model.lastError == nil)
    }

    @Test("ログは指定行数の末尾を返す")
    func loadsLogs() async throws {
        let runtime = InMemoryContainerRuntime()
        try await makeRunning("web", in: runtime)
        for line in ["a", "b", "c"] { await runtime.appendLog(id: "web", line: line) }
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())

        #expect(await model.logs(for: "web", tailLines: 2) == ["b", "c"])
    }
}
