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
                Text("An agent is asking for approval: \(description)").font(.callout.weight(.semibold))
                Text(request.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Deny", role: .cancel) { Task { await model.respond(to: request, isApproved: false) } }
            Button("Allow") { Task { await model.respond(to: request, isApproved: true) } }
                .buttonStyle(.borderedProminent)
        }
    }

    private var description: String {
        switch request.kind {
        case .networkSandbox: String(localized: "Create a sandbox with network access")
        case .readUnmanagedLogs: String(localized: "Read logs of a container not managed by Pier")
        case .modifyUserProject: String(localized: "Change a Compose project not created by an agent")
        }
    }
}
