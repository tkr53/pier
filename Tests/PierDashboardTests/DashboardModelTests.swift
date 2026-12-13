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

    @Test("表示用のセクションはプロジェクト、サンドボックス、その他の順で、空のグループは出さない")
    func sectionsInDisplayOrder() {
        let containers = [
            ContainerSummary(id: "manual", image: "redis", status: .running),
            ContainerSummary(id: "shop-web", image: "nginx", status: .running, labels: [ComposeLabel.project: "shop"]),
            ContainerSummary(id: "shop-db", image: "postgres", status: .stopped, labels: [ComposeLabel.project: "shop"]),
            ContainerSummary(id: "blog-db", image: "postgres", status: .stopped, labels: [ComposeLabel.project: "blog"]),
        ]

        let sections = ContainerGroups(containers).sections

        #expect(sections.map(\.kind) == [.project("blog"), .project("shop"), .others])
        #expect(sections[1].containers.map(\.id) == ["shop-db", "shop-web"])
        #expect(sections.map(\.runningCount) == [0, 1, 1])
        #expect(Set(sections.map(\.id)).count == sections.count)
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

    /// stop を外から解放するまで止めておき、操作中の状態を観察できるようにする。
    actor GatedStopRuntime: ContainerRuntime {
        let base = InMemoryContainerRuntime()
        private(set) var stopCallCount = 0
        private var gate: CheckedContinuation<Void, Never>?

        func release() {
            gate?.resume()
            gate = nil
        }

        var isWaiting: Bool { gate != nil }

        func stop(id: String) async throws {
            stopCallCount += 1
            await withCheckedContinuation { gate = $0 }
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

    @Test("操作中のコンテナはpendingになり、同じコンテナへの重ねた操作は送らない")
    func ignoresRepeatedActionsWhilePending() async throws {
        let runtime = GatedStopRuntime()
        try await runtime.base.create(ContainerSpec(id: "web", image: "nginx"))
        try await runtime.base.start(id: "web")
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())

        let firstStop = Task { await model.stop(id: "web") }
        while !(await runtime.isWaiting) { await Task.yield() }

        #expect(model.isPending(id: "web"))
        await model.stop(id: "web")
        await model.delete(id: "web")

        await runtime.release()
        await firstStop.value

        #expect(await runtime.stopCallCount == 1)
        #expect(model.isPending(id: "web") == false)
        #expect(model.groups.others.first?.status == .stopped)
    }

    @Test("refreshで期限切れのサンドボックスを消す")
    func reapsExpiredSandboxesOnRefresh() async throws {
        let runtime = InMemoryContainerRuntime()
        let clock = StepClock()
        let sandboxes = SandboxManager(runtime: runtime, now: clock.now)
        let expiring = try await sandboxes.create(ttl: .seconds(60))
        let keeping = try await sandboxes.create(ttl: .seconds(3600))
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog(), now: clock.now)

        clock.advance(120)
        await model.refresh()

        #expect(model.groups.sandboxes.map(\.id) == [keeping.id])
        #expect(!(try await runtime.list().map(\.id)).contains(expiring.id))
        #expect(model.lastError == nil)
    }

    @Test("refreshで restart 指定のある止まったコンテナを起動し直す")
    func restartsExitedComposeContainersOnRefresh() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-api", image: "api", labels: [
            ComposeLabel.project: "shop", ComposeLabel.service: "api", ComposeLabel.restart: "unless-stopped",
        ]))
        let log = MemoryLog()
        await log.append(ActivityEvent(actor: .cli, action: .start, target: "shop-api"))
        let model = DashboardModel(runtime: runtime, activityLog: log, now: StepClock().now)

        await model.refresh()

        #expect(try await runtime.list().first?.status == .running)
        #expect(model.groups.runningCount == 1)
        #expect(model.lastError == nil)
    }

    private func makeApprovalChannel() -> FileApprovalChannel {
        FileApprovalChannel(directory: FileManager.default.temporaryDirectory.appendingPathComponent("pier-approvals-\(UUID().uuidString)"))
    }

    @Test("refreshで生存を知らせ、承認待ちを読み込む")
    func refreshPublishesHeartbeatAndPendingApprovals() async throws {
        let channel = makeApprovalChannel()
        let model = DashboardModel(runtime: InMemoryContainerRuntime(), activityLog: MemoryLog(), approvals: channel)
        #expect(channel.isApproverAlive == false)

        await model.refresh()
        #expect(channel.isApproverAlive)

        let request = ApprovalRequest(kind: .networkSandbox, title: "Create a sandbox with network access", detail: "alpine")
        try channel.submit(request)
        await model.refresh()

        #expect(model.pendingApprovals.map(\.id) == [request.id])
    }

    @Test("承認・拒否は応答として書き、操作ログにGUIの操作として残す")
    func respondingRecordsDecision() async throws {
        let channel = makeApprovalChannel()
        let log = MemoryLog()
        let model = DashboardModel(runtime: InMemoryContainerRuntime(), activityLog: log, approvals: channel)
        let approved = ApprovalRequest(kind: .networkSandbox, title: "network", detail: "python:3.13-alpine")
        let denied = ApprovalRequest(kind: .readUnmanagedLogs, title: "logs", detail: "personal-db")
        try channel.submit(approved)
        try channel.submit(denied)
        await model.refresh()

        await model.respond(to: approved, isApproved: true)
        await model.respond(to: denied, isApproved: false)

        #expect(try channel.response(for: approved.id) == true)
        #expect(try channel.response(for: denied.id) == false)
        #expect(model.pendingApprovals.isEmpty)
        let events = await log.events
        #expect(events.map(\.action) == [.approve, .deny])
        #expect(events.allSatisfy { $0.actor == .gui })
        #expect(events.map(\.target) == ["python:3.13-alpine", "personal-db"])
    }
}

@Suite("DashboardModel のボリュームとネットワーク")
@MainActor
struct DashboardResourceTests {
    actor MemoryLog: ActivityLog {
        var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    private let runtime = InMemoryContainerRuntime()
    private let resources = InMemoryResourceRuntime()

    private func makeModel() -> DashboardModel {
        DashboardModel(runtime: runtime, activityLog: MemoryLog(), resources: resources)
    }

    @Test("refresh でボリュームとネットワークを、使っているコンテナと合わせて読み込む")
    func refreshLoadsResources() async throws {
        try await resources.createVolume(name: "data", labels: [:])
        try await runtime.create(ContainerSpec(id: "db", image: "postgres", volumes: [VolumeMount(source: .named("data"), target: "/data")]))
        let model = makeModel()

        await model.refresh()

        #expect(model.volumes.map(\.name) == ["data"])
        #expect(model.volumes.first?.usedBy == ["db"])
        #expect(model.networks.map(\.name) == ["default"])
        #expect(model.networks.first?.usedBy == ["db"])
    }

    @Test("作成した資源はすぐ一覧に出る。サブネットは前後の空白を除き、空ならデーモンに任せる")
    func createsResources() async throws {
        let model = makeModel()

        #expect(await model.createVolume(name: " data "))
        #expect(await model.createNetwork(name: "backend", subnet: "  "))
        #expect(await model.createNetwork(name: "frontend", subnet: " 192.168.100.0/24 "))

        #expect(model.volumes.map(\.name) == ["data"])
        #expect(model.networks.map(\.name) == ["backend", "default", "frontend"])
        #expect(model.networks.first { $0.name == "backend" }?.summary.ipv4Subnet == nil)
        #expect(model.networks.first { $0.name == "frontend" }?.summary.ipv4Subnet == "192.168.100.0/24")
    }

    @Test("作成や削除に失敗したら false を返して理由を lastError に残し、一覧は変えない")
    func reportsFailures() async throws {
        try await resources.createVolume(name: "data", labels: [:])
        try await runtime.create(ContainerSpec(id: "db", image: "postgres", volumes: [VolumeMount(source: .named("data"), target: "/data")]))
        let model = makeModel()
        await model.refresh()

        #expect(await model.createVolume(name: "data") == false)
        await model.deleteVolume(name: "data")
        #expect(model.lastError == ResourceError.inUse(name: "data", containers: ["db"]).description)
        #expect(model.volumes.map(\.name) == ["data"])

        await model.deleteNetwork(name: "default")
        #expect(model.lastError == ResourceError.builtinNetwork(name: "default").description)
    }

    @Test("資源を渡さなければ一覧は空のまま、コンテナの表示には影響しない")
    func worksWithoutResources() async throws {
        let model = DashboardModel(runtime: runtime, activityLog: MemoryLog())
        await model.refresh()
        #expect(model.volumes.isEmpty)
        #expect(model.networks.isEmpty)
        #expect(model.lastError == nil)
    }
}
