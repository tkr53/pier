import PierCore
import Testing
@testable import PierMCP

@Suite("承認依頼の依頼元")
struct RequesterLabelingApproverTests {
    actor RecordingApprover: ApprovalProvider {
        private(set) var requests: [ApprovalRequest] = []
        func decide(_ request: ApprovalRequest) -> ApprovalDecision {
            requests.append(request)
            return .approved
        }
    }

    @Test("接続してきたクライアントの名前を依頼元として付けて渡す")
    func labelsRequestWithClientName() async {
        let reference = ServerReference()
        await reference.setClientName("Claude Code")
        let base = RecordingApprover()

        let decision = await RequesterLabelingApprover(base: base, server: reference)
            .decide(ApprovalRequest(kind: .networkSandbox, title: "t", detail: "alpine"))

        #expect(decision == .approved)
        #expect(await base.requests.map(\.requester) == ["Claude Code"])
    }

    @Test("初期化前でクライアント名が分からなければ依頼元は空のまま渡す")
    func leavesRequesterEmptyBeforeInitialize() async {
        let base = RecordingApprover()

        _ = await RequesterLabelingApprover(base: base, server: ServerReference())
            .decide(ApprovalRequest(kind: .networkSandbox, title: "t", detail: "alpine"))

        #expect(await base.requests.map(\.requester) == [nil])
    }
}
