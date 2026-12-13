import PierCore
import PierDashboard
import SwiftUI

struct ApprovalBanner: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        if !model.pendingApprovals.isEmpty {
            VStack(spacing: 8) {
                ForEach(model.pendingApprovals) { request in
                    ApprovalRow(request: request)
                }
            }
            .padding(10)
        }
    }
}

struct ApprovalRow: View {
    private static let accentWidth: CGFloat = 3
    private static let cornerRadius: CGFloat = 10

    @Environment(DashboardModel.self) private var model
    let request: ApprovalRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: request.symbolName).foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.displayTitle).font(.callout.weight(.semibold))
                    Text(request.requesterLine).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                // MCP 側はこの時刻を過ぎると拒否として返すので、判断の猶予が見えるようにする
                Text(timerInterval: Date.now...deadline, countsDown: true)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            // エージェントが渡した値は説明文と見分けがつくよう、等幅の枠に分けて省略せずに見せる
            Text(request.detail)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Deny", role: .cancel) { Task { await model.respond(to: request, isApproved: false) } }
                Button("Allow") { Task { await model.respond(to: request, isApproved: true) } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.background.secondary, in: .rect(cornerRadius: Self.cornerRadius))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Self.cornerRadius, bottomLeadingRadius: Self.cornerRadius)
                .fill(.orange)
                .frame(width: Self.accentWidth)
        }
        .overlay { RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(.separator) }
    }

    private var deadline: Date {
        request.requestedAt.addingTimeInterval(TimeInterval(FileApprovalProvider.defaultTimeout.components.seconds))
    }
}

/// カードとシステム通知で同じ言い方になるよう、表示用の文言はここにまとめる。
extension ApprovalRequest {
    var requesterLine: String {
        guard let requester else { return String(localized: "An agent is asking for approval") }
        return String(localized: "\(requester) is asking for approval")
    }

    var symbolName: String {
        switch kind {
        case .networkSandbox: "network"
        case .readUnmanagedLogs: "doc.text.magnifyingglass"
        case .modifyUserProject: "square.stack.3d.up"
        }
    }

    var displayTitle: String {
        switch kind {
        case .networkSandbox: String(localized: "Create a sandbox with network access")
        case .readUnmanagedLogs: String(localized: "Read logs of a container not managed by Pier")
        case .modifyUserProject: String(localized: "Change a Compose project not created by an agent")
        }
    }
}
