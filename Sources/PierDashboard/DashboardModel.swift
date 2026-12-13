import Foundation
import Observation
import PierCore
import PierLocalization
import RuntimeKit

/// 画面の状態をまとめて持つ。操作の記録は渡されたランタイム（GUI用に包んだもの）に任せ、ここでは関知しない。
@Observable
@MainActor
public final class DashboardModel {
    public static let activityLimit = 200

    public private(set) var groups = ContainerGroups()
    public private(set) var activity: [ActivityEvent] = []
    public private(set) var histories: [String: MetricsHistory] = [:]
    public private(set) var lastError: String?
    public private(set) var pendingApprovals: [ApprovalRequest] = []
    public private(set) var volumes: [VolumeInfo] = []
    public private(set) var networks: [NetworkInfo] = []
    private var pendingIDs: Set<String> = []

    private let runtime: any ContainerRuntime
    private let activityLog: any ActivityLog
    private let now: @Sendable () -> Date
    private let sandboxes: SandboxManager
    private let restarts: RestartSupervisor
    private let approvals: FileApprovalChannel?
    private let resources: (any ResourceRuntime)?

    /// approvals を渡すと、MCP サーバーからの承認待ちを受け付ける（GUI が承認者として名乗り出る）。
    /// resources を渡すと、ボリュームとネットワークも一覧・操作できる。
    public init(
        runtime: any ContainerRuntime,
        activityLog: any ActivityLog,
        approvals: FileApprovalChannel? = nil,
        resources: (any ResourceRuntime)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runtime = runtime
        self.activityLog = activityLog
        self.approvals = approvals
        self.resources = resources
        self.now = now
        self.sandboxes = SandboxManager(runtime: runtime, now: now)
        self.restarts = RestartSupervisor(runtime: runtime, activityLog: activityLog, now: now)
    }

    public func refresh() async {
        do {
            var containers = try await runtime.list()
            // GUI は常駐しているので、エージェントが破棄し忘れたサンドボックスの後片付けをここで担う
            if containers.contains(where: isExpiredSandbox) {
                try await sandboxes.reapExpired()
                containers = try await runtime.list()
            }
            // apple/container には Compose の restart がないため、常駐する GUI が止まったサービスを起動し直す
            if containers.contains(where: isRestartable), !(try await restarts.restartExited()).isEmpty {
                containers = try await runtime.list()
            }
            groups = ContainerGroups(containers)
            activity = try await activityLog.recent(limit: Self.activityLimit).reversed()
            await recordMetrics(for: containers.filter { $0.status == .running }.map(\.id))
            if let resources {
                volumes = ResourceManager.volumes(try await resources.listVolumes(), usedBy: containers)
                networks = ResourceManager.networks(try await resources.listNetworks(), usedBy: containers)
            }
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
        refreshApprovals()
    }

    public func isPending(id: String) -> Bool {
        pendingIDs.contains(id)
    }

    /// 承認はコンテナ一覧の取得に失敗しても受け付けられるよう、別に扱う。
    private func refreshApprovals() {
        guard let approvals else { return }
        do {
            try approvals.markApproverAlive()
            pendingApprovals = try approvals.pendingRequests()
        } catch {
            lastError = String(localized: "Could not load pending approvals: \(String(describing: error))", bundle: .pierLocalized)
        }
    }

    public func respond(to request: ApprovalRequest, isApproved: Bool) async {
        guard let approvals else { return }
        do {
            try approvals.respond(to: request.id, isApproved: isApproved)
        } catch {
            lastError = String(localized: "Could not write the approval response: \(String(describing: error))", bundle: .pierLocalized)
            return
        }
        pendingApprovals.removeAll { $0.id == request.id }
        await activityLog.append(ActivityEvent(actor: .gui, action: isApproved ? .approve : .deny, target: request.detail, detail: request.title))
    }

    private func isExpiredSandbox(_ container: ContainerSummary) -> Bool {
        guard container.labels[SandboxLabel.sandbox] == "true", let expiresAt = SandboxInfo(container).expiresAt else { return false }
        return expiresAt <= now()
    }

    public func start(id: String) async { await start(ids: [id]) }
    public func stop(id: String) async { await perform(on: id) { try await $0.stop(id: id) } }
    public func delete(id: String) async { await perform(on: id) { try await $0.delete(id: id) } }

    /// 選んだうち止まっているものを依存先から順に起動し、Compose のものはサービス名で引けるよう /etc/hosts を書き直す。
    /// 一覧にまだないものも試し、なければ失敗として知らせる。
    public func start(ids: Set<String>) async {
        let known = groups.all.filter { ids.contains($0.id) }
        let unknownIDs = ids.subtracting(known.map(\.id))
        let unknown = unknownIDs.map { ContainerSummary(id: $0, image: "", status: .unknown) }
        let stages = ComposeOrchestrator.startupStages(known.filter { $0.status != .running } + unknown)
        let projectsByID = Dictionary(uniqueKeysWithValues: known.compactMap { container in
            container.labels[ComposeLabel.project].map { (container.id, $0) }
        })
        await performBulk(inStages: stages.map { Set($0.map(\.id)) }) { runtime, id in
            try await runtime.start(id: id)
        } afterward: { runtime, startedIDs in
            let projects = Set(startedIDs.compactMap { projectsByID[$0] })
            var failures: [String] = []
            for project in projects.sorted() {
                do {
                    try await ComposeOrchestrator(runtime: runtime).refreshHosts(projectName: project)
                } catch {
                    failures.append("\(project): \(error)")
                }
            }
            return failures
        }
    }

    /// 選んだうち実行中のものだけを止める。
    public func stop(ids: Set<String>) async {
        let runningIDs = ids.filter { id in groups.all.contains { $0.id == id && $0.status == .running } }
        await performBulk(inStages: [runningIDs]) { runtime, id in try await runtime.stop(id: id) }
    }

    /// 実行中のものは止めてから消す。
    public func delete(ids: Set<String>) async {
        let runningIDs = Set(groups.all.filter { $0.status == .running }.map(\.id))
        await performBulk(inStages: [ids]) { runtime, id in
            if runningIDs.contains(id) {
                try await runtime.stop(id: id)
            }
            try await runtime.delete(id: id)
        }
    }

    @discardableResult
    public func createVolume(name: String) async -> Bool {
        await performOnResources { try await $0.createVolume(name: name.trimmingCharacters(in: .whitespaces)) }
    }

    public func deleteVolume(name: String) async {
        await performOnResources { try await $0.deleteVolume(name: name) }
    }

    @discardableResult
    public func createNetwork(name: String, subnet: String) async -> Bool {
        let trimmedSubnet = subnet.trimmingCharacters(in: .whitespaces)
        return await performOnResources {
            try await $0.createNetwork(name: name.trimmingCharacters(in: .whitespaces), subnet: trimmedSubnet.isEmpty ? nil : trimmedSubnet)
        }
    }

    public func deleteNetwork(name: String) async {
        await performOnResources { try await $0.deleteNetwork(name: name) }
    }

    /// 作成用のシートを閉じてよいか判断できるよう、成否を返す。
    @discardableResult
    private func performOnResources(_ action: (ResourceManager) async throws -> Void) async -> Bool {
        guard let resources else { return false }
        do {
            try await action(ResourceManager(resources: resources, containers: runtime))
            await refresh()
            return true
        } catch {
            lastError = String(describing: error)
            return false
        }
    }

    public func logs(for id: String, tailLines: Int) async -> [String] {
        do {
            return try await runtime.logs(id: id, tailLines: tailLines)
        } catch {
            lastError = String(describing: error)
            return []
        }
    }

    private func perform(on id: String, _ action: @Sendable (any ContainerRuntime) async throws -> Void) async {
        // 停止は数秒かかることがあり、その間の連打を同じコンテナへの重複操作として送らないため
        guard pendingIDs.insert(id).inserted else { return }
        defer { pendingIDs.remove(id) }
        do {
            try await action(runtime)
            await refresh()
        } catch {
            lastError = String(describing: error)
        }
    }

    /// 1件ずつ待つと停止の数秒が件数分積み重なるため、段階の中は並べて送る。1件が失敗しても残りは続け、読み直したあとに失敗をまとめて知らせる。
    private func performBulk(
        inStages stages: [Set<String>],
        _ action: @escaping @Sendable (any ContainerRuntime, String) async throws -> Void,
        afterward: @Sendable (any ContainerRuntime, Set<String>) async -> [String] = { _, _ in [] }
    ) async {
        let targetIDs = Set(stages.joined()).filter { pendingIDs.insert($0).inserted }
        defer { pendingIDs.subtract(targetIDs) }
        let runtime = runtime
        var succeededIDs: Set<String> = []
        var failures: [String] = []
        for stage in stages {
            let results = await withTaskGroup(of: (String, String?).self) { group in
                for id in stage where targetIDs.contains(id) {
                    group.addTask {
                        do {
                            try await action(runtime, id)
                            return (id, nil)
                        } catch {
                            return (id, "\(id): \(error)")
                        }
                    }
                }
                var results: [(String, String?)] = []
                for await result in group { results.append(result) }
                return results
            }
            for (id, failure) in results {
                if let failure { failures.append(failure) } else { succeededIDs.insert(id) }
            }
        }
        failures += await afterward(runtime, succeededIDs)
        await refresh()
        if !failures.isEmpty {
            lastError = failures.sorted().joined(separator: "\n")
        }
    }

    private func recordMetrics(for runningIDs: [String]) async {
        let runtime = runtime
        let samples = await withTaskGroup(of: (String, ContainerMetrics?).self) { group in
            for id in runningIDs {
                // 一覧取得と統計取得の間に止まったコンテナは失敗するが、次の周期で一覧から消えるので点を飛ばすだけでよい
                group.addTask { (id, try? await runtime.stats(id: id)) }
            }
            var collected: [String: ContainerMetrics] = [:]
            for await (id, metrics) in group {
                collected[id] = metrics
            }
            return collected
        }
        let timestamp = now()
        var updated = histories.filter { runningIDs.contains($0.key) }
        for (id, metrics) in samples {
            updated[id, default: MetricsHistory()].record(metrics, at: timestamp)
        }
        histories = updated
    }

    private func isRestartable(_ container: ContainerSummary) -> Bool {
        container.status == .stopped && container.labels[ComposeLabel.restart].map { $0 != "no" } == true
    }
}
