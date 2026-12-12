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
    /// 一覧で止まったと見えても、終了待ちの返事はまだ届いていないことがある。これを過ぎたら分からないものとして扱う。
    public static let exitCodeGracePeriod: TimeInterval = 5

    private let runtime: any ContainerRuntime
    private let activityLog: any ActivityLog
    private let now: @Sendable () -> Date
    private var attempts: [String: Int] = [:]
    private var lastRestartAt: [String: Date] = [:]
    /// このアプリが動いているのを見たコンテナ。操作ログは上限で古い記録が消えるため、記録がなくても止まったと分かるものに使う。
    private var observedRunning: Set<String> = []
    /// apple/container は終わったコンテナの終了コードを残さないので、on-failure のコンテナは動いている間に終了を待っておく。
    private var exitWatchers: [String: Task<Void, Never>] = [:]
    private var exitCodes: [String: Int32] = [:]
    private var stoppedSince: [String: Date] = [:]

    public init(runtime: any ContainerRuntime, activityLog: any ActivityLog, now: @escaping @Sendable () -> Date = Date.init) {
        self.runtime = runtime
        self.activityLog = activityLog
        self.now = now
    }

    deinit {
        for watcher in exitWatchers.values { watcher.cancel() }
    }

    func knownExitCode(of id: String) -> Int32? {
        exitCodes[id]
    }

    /// 起動し直したコンテナの ID を返す。1つ失敗しても残りは続け、最後に最初の失敗を投げる。
    @discardableResult
    public func restartExited() async throws -> [String] {
        let currentTime = now()
        let containers = try await runtime.list().filter { policy(of: $0) != nil }
        let running = containers.filter { $0.status == .running }
        observedRunning.formUnion(running.map(\.id))
        resetStableContainers(running, at: currentTime)
        stopWatching(except: Set(containers.map(\.id)))
        for container in running {
            stoppedSince[container.id] = nil
            if isOnFailure(container), exitWatchers[container.id] == nil {
                watch(container.id) { [runtime] in try await runtime.waitForExit(id: container.id) }
            }
        }

        let stopped = containers.filter { $0.status == .stopped }
        guard !stopped.isEmpty else { return [] }
        let latestActions = try await latestLifecycleActions()

        var restarted: [String] = []
        var firstError: (any Error)?
        for container in stopped where isUnexpectedlyStopped(container.id, latestActions: latestActions)
            && isFailureOrUnknown(container, at: currentTime) && shouldRestart(container, at: currentTime) {
            // 起動に失敗し続けるコンテナも回数と待ち時間で抑えるよう、試す前に数える
            attempts[container.id, default: 0] += 1
            lastRestartAt[container.id] = currentTime
            do {
                if isOnFailure(container) {
                    // すぐ落ちても終了コードを取りこぼさないよう、起動より前に待ちを登録する
                    let waiter = try await runtime.startWaitingForExit(id: container.id)
                    watch(container.id, with: waiter)
                } else {
                    try await runtime.start(id: container.id)
                }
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

    private func isOnFailure(_ container: ContainerSummary) -> Bool {
        if case .onFailure = policy(of: container) { return true }
        return false
    }

    /// 終了コードが分からないときは、落ちたサービスを放置しないよう失敗とみなす。
    private func isFailureOrUnknown(_ container: ContainerSummary, at currentTime: Date) -> Bool {
        guard isOnFailure(container) else { return true }
        let id = container.id
        if exitWatchers[id] != nil {
            let since = stoppedSince[id] ?? currentTime
            stoppedSince[id] = since
            guard currentTime.timeIntervalSince(since) >= Self.exitCodeGracePeriod else { return false }
            exitWatchers.removeValue(forKey: id)?.cancel()
            return true
        }
        return exitCodes[id] != 0
    }

    private func watch(_ id: String, with waiter: @escaping ExitCodeWaiter) {
        exitWatchers.removeValue(forKey: id)?.cancel()
        exitCodes[id] = nil
        stoppedSince[id] = nil
        exitWatchers[id] = Task { [weak self] in
            do {
                let exitCode = try await waiter()
                guard !Task.isCancelled else { return }
                await self?.recordExit(exitCode, of: id)
            } catch is CancellationError {
                return
            } catch {
                // 読めなかった終了コードは不明のまま残し、止まったときに失敗とみなす
                await self?.forgetWatcher(of: id)
            }
        }
    }

    private func recordExit(_ exitCode: Int32, of id: String) {
        exitCodes[id] = exitCode
        exitWatchers[id] = nil
    }

    private func forgetWatcher(of id: String) {
        exitWatchers[id] = nil
    }

    private func stopWatching(except ids: Set<String>) {
        for id in Set(exitWatchers.keys).union(exitCodes.keys).subtracting(ids) {
            exitWatchers.removeValue(forKey: id)?.cancel()
            exitCodes[id] = nil
            stoppedSince[id] = nil
        }
    }

    private func resetStableContainers(_ running: [ContainerSummary], at currentTime: Date) {
        for container in running {
            guard let last = lastRestartAt[container.id], currentTime.timeIntervalSince(last) >= Self.stableRunTime else { continue }
            attempts[container.id] = nil
            lastRestartAt[container.id] = nil
        }
    }

    /// 最後の記録が停止なら Pier から止めたもの。記録がなく動いているところも見ていなければ、履歴を確かめられないので起動しない。
    /// 作っただけのものは up がこれから起動するところで、ここで起動すると二重に起動し on-failure の回数も減らしてしまう。
    private func isUnexpectedlyStopped(_ id: String, latestActions: [String: ActivityAction]) -> Bool {
        switch latestActions[id] {
        case .stop: false
        case .create, nil: observedRunning.contains(id)
        case .some: true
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
