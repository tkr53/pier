import AppKit
import PierCore
import PierDashboard
import SwiftUI

struct MenuBarView: View {
    private static let recentAgentEventCount = 5

    @Environment(DashboardModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.pendingApprovals.isEmpty {
                ForEach(model.pendingApprovals) { ApprovalRow(request: $0) }
                Divider()
            }
            Text("\(model.groups.runningCount) running").font(.headline)
            let running = model.groups.all.filter { $0.status == .running }
            ForEach(running, id: \.id) { container in
                HStack {
                    StatusDot(status: container.status)
                    Text(container.id).lineLimit(1)
                    Spacer()
                    if let cpu = model.histories[container.id]?.latest?.cpuCores {
                        Text(String(format: "%.2f", cpu)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text("Recent agent activity").font(.subheadline.weight(.semibold))
            let agentEvents = model.activity.filter { $0.actor == .mcp }.prefix(Self.recentAgentEventCount)
            if agentEvents.isEmpty {
                Text("None").foregroundStyle(.secondary)
            } else {
                ForEach(agentEvents) { ActivityRow(event: $0) }
            }
            Divider()
            HStack {
                Button("Open Pier") {
                    openWindow(id: WindowID.main)
                    NSApplication.shared.activate()
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 380)
    }
}
