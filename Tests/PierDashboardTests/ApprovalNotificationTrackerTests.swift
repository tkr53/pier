import PierCore
import Testing
@testable import PierDashboard

@Suite("承認待ちの通知")
struct ApprovalNotificationTrackerTests {
    private func makeRequest() -> ApprovalRequest {
        ApprovalRequest(kind: .networkSandbox, title: "t", detail: "alpine")
    }

    @Test("新しく来た承認待ちだけを、Pier が前面にないときに通知する")
    func notifiesOnlyNewRequestsWhileInactive() {
        var tracker = ApprovalNotificationTracker()
        let first = makeRequest()
        let second = makeRequest()

        let initial = tracker.update(pending: [first], isAppActive: false)
        let next = tracker.update(pending: [first, second], isAppActive: false)

        #expect(initial.toNotify == [first])
        #expect(next.toNotify == [second])
    }

    @Test("Pier を見ている間に来たものは通知せず、後で前面から外れても通知し直さない")
    func skipsRequestsSeenWhileActive() {
        var tracker = ApprovalNotificationTracker()
        let request = makeRequest()

        let whileActive = tracker.update(pending: [request], isAppActive: true)
        let afterLeaving = tracker.update(pending: [request], isAppActive: false)

        #expect(whileActive.toNotify.isEmpty)
        #expect(afterLeaving.toNotify.isEmpty)
    }

    @Test("答えた・時間切れなどで待ちから消えたものは、出した通知を取り下げる")
    func withdrawsResolvedRequests() {
        var tracker = ApprovalNotificationTracker()
        let answered = makeRequest()
        let waiting = makeRequest()
        _ = tracker.update(pending: [answered, waiting], isAppActive: false)

        let changes = tracker.update(pending: [waiting], isAppActive: false)

        #expect(changes.toWithdraw == [answered.id])
        #expect(changes.toNotify.isEmpty)
    }
}
