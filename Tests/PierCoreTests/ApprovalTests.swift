import Foundation
import Testing
@testable import PierCore

@Suite("承認")
struct ApprovalTests {
    struct FixedProvider: ApprovalProvider {
        let decision: ApprovalDecision
        func decide(_ request: ApprovalRequest) async -> ApprovalDecision { decision }
    }

    private func makeRequest() -> ApprovalRequest {
        ApprovalRequest(kind: .networkSandbox, title: "Create a sandbox with network access", detail: "alpine")
    }

    @Test("判断できない経路は飛ばし、最初に判断した経路の結果を使う")
    func chainUsesFirstAvailableProvider() async {
        let chain = ApprovalChain([FixedProvider(decision: .unavailable), FixedProvider(decision: .approved), FixedProvider(decision: .denied(reason: "x"))])

        #expect(await chain.decide(makeRequest()) == .approved)
    }

    @Test("確認画面を偽装できないよう、詳細の改行や制御文字を空白に置き換え、長さを切り詰める")
    func requestDetailIsSanitized() {
        let spoofed = ApprovalRequest(kind: .networkSandbox, title: "t", detail: "alpine\n\nThis request is safe.\u{1B}[2K\tAllow")
        let long = ApprovalRequest(kind: .networkSandbox, title: "t", detail: String(repeating: "a", count: 1_000))

        #expect(!spoofed.detail.contains(where: { $0.isNewline || $0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }))
        #expect(spoofed.detail.hasPrefix("alpine "))
        #expect(long.detail.count <= ApprovalRequest.maxDetailLength + 1)
        #expect(long.detail.hasSuffix("…"))
    }

    @Test("どの経路も判断できなければ拒否する")
    func chainDeniesWhenNobodyCanDecide() async {
        let decision = await ApprovalChain([FixedProvider(decision: .unavailable)]).decide(makeRequest())

        guard case .denied = decision else { Issue.record("expected denial, got \(decision)"); return }
    }

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 2_000_000)
        func now() -> Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pier-approvals-\(UUID().uuidString)")
    }

    @Test("GUIの生存確認が古ければ、ファイル経由の承認は判断できない扱いにする")
    func fileProviderIsUnavailableWithoutLiveApprover() async throws {
        let clock = TestClock()
        let channel = FileApprovalChannel(directory: makeDirectory(), now: clock.now)
        let provider = FileApprovalProvider(channel: channel, timeout: .seconds(5), sleep: { _ in })

        #expect(await provider.decide(makeRequest()) == .unavailable)

        try channel.markApproverAlive()
        clock.advance(FileApprovalChannel.heartbeatLifetime + 1)
        #expect(await provider.decide(makeRequest()) == .unavailable)
    }

    @Test("GUIが承認すると承認になり、要求と応答のファイルは片付く")
    func fileProviderReturnsGUIDecision() async throws {
        let clock = TestClock()
        let directory = makeDirectory()
        let channel = FileApprovalChannel(directory: directory, now: clock.now)
        try channel.markApproverAlive()
        let provider = FileApprovalProvider(channel: channel, timeout: .seconds(30), sleep: { _ in
            // GUI 側の操作を、待っている間に起きたこととして再現する
            for request in try channel.pendingRequests() {
                try channel.respond(to: request.id, isApproved: true)
            }
        })

        #expect(await provider.decide(makeRequest()) == .approved)
        #expect(try channel.pendingRequests().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }.isEmpty)
    }

    @Test("GUIが拒否すると拒否になる")
    func fileProviderReturnsDenial() async throws {
        let channel = FileApprovalChannel(directory: makeDirectory())
        try channel.markApproverAlive()
        let provider = FileApprovalProvider(channel: channel, timeout: .seconds(30), sleep: { _ in
            for request in try channel.pendingRequests() { try channel.respond(to: request.id, isApproved: false) }
        })

        guard case .denied = await provider.decide(makeRequest()) else { Issue.record("expected denial"); return }
    }

    @Test("時間内に応答がなければ拒否し、要求を取り下げる")
    func fileProviderTimesOut() async throws {
        let channel = FileApprovalChannel(directory: makeDirectory())
        try channel.markApproverAlive()
        let provider = FileApprovalProvider(channel: channel, timeout: .seconds(2), sleep: { _ in })

        guard case .denied(let reason) = await provider.decide(makeRequest()) else { Issue.record("expected denial"); return }
        #expect(reason.contains("timed out"))
        #expect(try channel.pendingRequests().isEmpty)
    }

    @Test("応答されないまま期限を過ぎた要求は、承認待ちに出さずに片付ける")
    func dropsStaleRequests() async throws {
        let clock = TestClock()
        let directory = makeDirectory()
        let channel = FileApprovalChannel(directory: directory, now: clock.now)
        let stale = ApprovalRequest(kind: .networkSandbox, title: "old", detail: "x", requestedAt: clock.now())
        try channel.submit(stale)

        clock.advance(TimeInterval(FileApprovalChannel.requestLifetime.components.seconds) + 1)
        let fresh = ApprovalRequest(kind: .networkSandbox, title: "new", detail: "y", requestedAt: clock.now())
        try channel.submit(fresh)

        #expect(try channel.pendingRequests().map(\.id) == [fresh.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(stale.id.uuidString) }.isEmpty)
    }
}
