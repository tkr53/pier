import Foundation
import PierCore

/// 承認待ちの一覧の変化から、システム通知を出すものと取り下げるものを決める。
public struct ApprovalNotificationTracker: Sendable {
    public struct Changes: Equatable, Sendable {
        public var toNotify: [ApprovalRequest] = []
        public var toWithdraw: [UUID] = []
    }

    private var seen: Set<UUID> = []

    public init() {}

    /// Pier を見ている間に来たものはカードで気づけるので通知しない。後から前面を外れても、同じ依頼を改めて鳴らさない。
    public mutating func update(pending: [ApprovalRequest], isAppActive: Bool) -> Changes {
        let pendingIDs = Set(pending.map(\.id))
        var changes = Changes()
        changes.toNotify = isAppActive ? [] : pending.filter { !seen.contains($0.id) }
        changes.toWithdraw = seen.subtracting(pendingIDs).sorted { $0.uuidString < $1.uuidString }
        seen = pendingIDs
        return changes
    }
}
