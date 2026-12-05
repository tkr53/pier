import Foundation

public enum ApprovalKind: String, Codable, Sendable {
    case networkSandbox = "network_sandbox"
    case readUnmanagedLogs = "read_unmanaged_logs"
}

public struct ApprovalRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: ApprovalKind
    public var title: String
    public var detail: String
    public var requestedAt: Date

    public init(id: UUID = UUID(), kind: ApprovalKind, title: String, detail: String, requestedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.requestedAt = requestedAt
    }
}

public enum ApprovalDecision: Sendable, Equatable {
    case approved
    case denied(reason: String)
    /// この経路では人に確認できない（GUI が起動していない、クライアントが elicitation に未対応など）。次の経路に任せる。
    case unavailable
}

public enum ApprovalError: Error, Equatable {
    case denied(reason: String)

    public static let noApproverReason = "No one is available to approve this. Open the Pier app, or use an MCP client that supports elicitation."
}

public protocol ApprovalProvider: Sendable {
    func decide(_ request: ApprovalRequest) async -> ApprovalDecision
}

/// 経路を順に試す。誰にも確認できないときは安全側に倒して拒否する。
public struct ApprovalChain: ApprovalProvider {
    private let providers: [any ApprovalProvider]

    public init(_ providers: [any ApprovalProvider]) {
        self.providers = providers
    }

    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        for provider in providers {
            let decision = await provider.decide(request)
            if decision != .unavailable { return decision }
        }
        return .denied(reason: ApprovalError.noApproverReason)
    }
}
