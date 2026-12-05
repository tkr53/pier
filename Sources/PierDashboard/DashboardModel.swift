import Foundation
import Observation
import PierCore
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
    private var pendingIDs: Set<String> = []

    private let runtime: any ContainerRuntime
    private let activityLog: any ActivityLog
    private let now: @Sendable () -> Date
    private let sandboxes: SandboxManager

    public init(runtime: any ContainerRuntime, activityLog: any ActivityLog, now: @escaping @Sendable () -> Date = Date.init) {
        self.runtime = runtime
        self.activityLog = activityLog
        self.now = now
        self.sandboxes = SandboxManager(runtime: runtime, now: now)
    }

    public func refresh() async {
        do {
            var containers = try await runtime.list()
            // GUI は常駐しているので、エージェントが破棄し忘れたサンドボックスの後片付けをここで担う
            if containers.contains(where: isExpiredSandbox) {
                try await sandboxes.reapExpired()
                containers = try await runtime.list()
            }
            groups = ContainerGroups(containers)
            activity = try await activityLog.recent(limit: Self.activityLimit).reversed()
            await recordMetrics(for: containers.filter { $0.status == .running }.map(\.id))
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
    }

    public func isPending(id: String) -> Bool {
        pendingIDs.contains(id)
    }

    private func isExpiredSandbox(_ container: ContainerSummary) -> Bool {
        guard container.labels[SandboxLabel.sandbox] == "true", let expiresAt = SandboxInfo(container).expiresAt else { return false }
        return expiresAt <= now()
    }

    public func start(id: String) async { await perform(on: id) { try await $0.start(id: id) } }
    public func stop(id: String) async { await perform(on: id) { try await $0.stop(id: id) } }
    public func delete(id: String) async { await perform(on: id) { try await $0.delete(id: id) } }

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
}
