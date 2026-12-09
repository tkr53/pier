import ComposeKit
import Foundation
import RuntimeKit

/// Compose の restart を担う。apple/container には再起動の仕組みがないため、常駐する Pier のアプリが定期的に呼ぶ。
public actor RestartSupervisor {
    /// Docker と同じく、この時間動き続けたら再起動の回数と待ち時間を数え直す。
    public static let stableRunTime: TimeInterval = 10
    private static let initialBackoff: TimeInterval = 1
    private static let maxBackoff: TimeInterval = 60
    private static let activityWindow = 2000
    private static let lifecycleActions: Set<ActivityAction> = [.create, .start, .stop]

    private let runtime: any ContainerRuntime
    private let activityLog: any ActivityLog
    private let now: @Sendable () -> Date
    private var attempts: [String: Int] = [:]
    private var lastRestartAt: [String: Date] = [:]
    /// このアプリが動いているのを見たコンテナ。操作ログは上限で古い記録が消えるため、記録がなくても止まったと分かるものに使う。
    private var observedRunning: Set<String> = []

    public init(runtime: any ContainerRuntime, activityLog: any ActivityLog, now: @escaping @Sendable () -> Date = Date.init) {
        self.runtime = runtime
        self.activityLog = activityLog
        self.now = now
    }

    /// 起動し直したコンテナの ID を返す。1つ失敗しても残りは続け、最後に最初の失敗を投げる。
    @discardableResult
    public func restartExited() async throws -> [String] {
        let currentTime = now()
        let containers = try await runtime.list().filter { policy(of: $0) != nil }
        let running = containers.filter { $0.status == .running }
        observedRunning.formUnion(running.map(\.id))
        resetStableContainers(running, at: currentTime)

        let stopped = containers.filter { $0.status == .stopped }
        guard !stopped.isEmpty else { return [] }
        let latestActions = try await latestLifecycleActions()

        var restarted: [String] = []
        var firstError: (any Error)?
        for container in stopped where isUnexpectedlyStopped(container.id, latestActions: latestActions) && shouldRestart(container, at: currentTime) {
            // 起動に失敗し続けるコンテナも回数と待ち時間で抑えるよう、試す前に数える
            attempts[container.id, default: 0] += 1
            lastRestartAt[container.id] = currentTime
            do {
                try await runtime.start(id: container.id)
                restarted.append(container.id)
            } catch {
                firstError = firstError ?? error
            }
        }
        await refreshHosts(for: containers.filter { restarted.contains($0.id) }, firstError: &firstError)
        if let firstError { throw firstError }
        return restarted
    }

    private func policy(of container: ContainerSummary) -> ComposeRestartPolicy? {
        guard let raw = container.labels[ComposeLabel.restart], let policy = try? ComposeRestartPolicy(parsing: raw), policy != .no else { return nil }
        return policy
    }

    private func resetStableContainers(_ running: [ContainerSummary], at currentTime: Date) {
        for container in running {
            guard let last = lastRestartAt[container.id], currentTime.timeIntervalSince(last) >= Self.stableRunTime else { continue }
            attempts[container.id] = nil
            lastRestartAt[container.id] = nil
        }
    }

    /// 最後の記録が停止なら Pier から止めたもの。記録がなく動いているところも見ていなければ、履歴を確かめられないので起動しない。
    private func isUnexpectedlyStopped(_ id: String, latestActions: [String: ActivityAction]) -> Bool {
        switch latestActions[id] {
        case .stop: false
        case .some: true
        case nil: observedRunning.contains(id)
        }
    }

    private func shouldRestart(_ container: ContainerSummary, at currentTime: Date) -> Bool {
        guard let policy = policy(of: container) else { return false }
        let attemptCount = attempts[container.id, default: 0]
        if case .onFailure(let maxRetries?) = policy, attemptCount >= maxRetries { return false }
        guard let last = lastRestartAt[container.id] else { return true }
        let backoff = min(Self.initialBackoff * pow(2, Double(max(attemptCount - 1, 0))), Self.maxBackoff)
        return currentTime.timeIntervalSince(last) >= backoff
    }

    private func latestLifecycleActions() async throws -> [String: ActivityAction] {
        var latestAction: [String: ActivityAction] = [:]
        for event in try await activityLog.recent(limit: Self.activityWindow) where Self.lifecycleActions.contains(event.action) && event.isSuccess {
            latestAction[event.target] = event.action
        }
        return latestAction
    }

    private func refreshHosts(for restarted: [ContainerSummary], firstError: inout (any Error)?) async {
        let projects = Set(restarted.compactMap { $0.labels[ComposeLabel.project] })
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        for project in projects.sorted() {
            do {
                try await orchestrator.refreshHosts(projectName: project)
            } catch ComposeError.hostsUpdateFailed(let failures) {
                // 常駐の GUI が毎回の更新で投げると一覧の更新まで止まり、バナーも次の更新で消えるので、ログに残して続ける
                for failure in failures {
                    await activityLog.append(ActivityEvent(
                        actor: .gui, action: .updateHosts, target: failure.containerID,
                        detail: "/etc/hosts", isSuccess: false, errorMessage: failure.reason
                    ))
                }
            } catch {
                firstError = firstError ?? error
            }
        }
    }
}
