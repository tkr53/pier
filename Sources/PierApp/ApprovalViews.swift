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
            .background(.yellow.opacity(0.15))
        }
    }
}

struct ApprovalRow: View {
    @Environment(DashboardModel.self) private var model
    let request: ApprovalRequest

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("エージェントが承認を求めています：\(description)").font(.callout.weight(.semibold))
                Text(request.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("拒否", role: .cancel) { Task { await model.respond(to: request, isApproved: false) } }
            Button("許可") { Task { await model.respond(to: request, isApproved: true) } }
                .buttonStyle(.borderedProminent)
        }
    }

    private var description: String {
        switch request.kind {
        case .networkSandbox: "ネットワーク有効のサンドボックスを作成"
        case .readUnmanagedLogs: "Pier 管理外のコンテナのログを読む"
        }
    }
}
