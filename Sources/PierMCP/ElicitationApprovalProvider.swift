import MCP
import PierCore

/// ツールの処理系はサーバーより先に作られるため、サーバーへの参照は後から差し込む。
public actor ServerReference {
    private(set) var server: Server?
    private(set) var clientName: String?

    public init() {}

    public func set(_ server: Server) {
        self.server = server
    }

    public func setClientName(_ name: String) {
        clientName = name
    }
}

/// どのエージェントからの依頼かを承認画面に出すため、接続中のクライアント名を依頼に付ける。
public struct RequesterLabelingApprover: ApprovalProvider {
    private let base: any ApprovalProvider
    private let reference: ServerReference

    public init(base: any ApprovalProvider, server reference: ServerReference) {
        self.base = base
        self.reference = reference
    }

    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        await base.decide(request.labeled(requester: await reference.clientName))
    }
}

/// Pier の GUI が起動していないときに、MCP クライアント（Claude Code など）に確認ダイアログを出させる。
public struct ElicitationApprovalProvider: ApprovalProvider {
    public static let defaultTimeout: Duration = .seconds(120)

    private let reference: ServerReference
    private let timeout: Duration

    public init(server reference: ServerReference, timeout: Duration = defaultTimeout) {
        self.reference = reference
        self.timeout = timeout
    }

    private struct TimedOut: Error {}

    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        guard let server = await reference.server else { return .unavailable }
        let message = "Pier: \(request.title)\n\(request.detail)\n\nAllow this?"
        let timeout = timeout
        let result: CreateElicitation.Result
        do {
            // ダイアログが放置されるとツール呼び出しが返らなくなるため、時間で打ち切る
            result = try await withThrowingTaskGroup(of: CreateElicitation.Result.self) { group in
                group.addTask { try await server.requestElicitation(message: message, requestedSchema: Elicitation.RequestSchema()) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw TimedOut()
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw TimedOut() }
                return first
            }
        } catch is TimedOut {
            return .denied(reason: "The confirmation in the MCP client timed out after \(timeout.components.seconds) seconds.")
        } catch {
            // クライアントが elicitation に対応していない場合もここに来る。判断できないとして次の経路に任せる
            return .unavailable
        }
        switch result.action {
        case .accept: return .approved
        case .decline: return .denied(reason: "The user declined in the MCP client.")
        case .cancel: return .denied(reason: "The user dismissed the confirmation in the MCP client.")
        }
    }
}
