import PierCore
import PierDashboard
import SwiftUI

struct OverviewView: View {
    private static let recentEventCount = 8
    private static let agentWindow: TimeInterval = 60 * 60

    @Environment(DashboardModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    StatTile(title: "Running", value: model.groups.runningCount, systemImage: "play.circle")
                    StatTile(title: "Compose", value: model.groups.projects.count, systemImage: "square.stack.3d.up")
                    StatTile(title: "Sandboxes", value: model.groups.sandboxes.count, systemImage: "shippingbox")
                    StatTile(title: "Agent actions (1 hour)", value: agentActionCount, systemImage: "sparkles")
                }
                GroupBox("Recent activity") {
                    if model.activity.isEmpty {
                        Text("No activity yet").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(model.activity.prefix(Self.recentEventCount)) { ActivityRow(event: $0) }
                        }
                    }
                }
                Button("View all activity") { selection = .activity }.buttonStyle(.link)
            }
            .padding(20)
        }
        .navigationTitle("Overview")
    }

    private var agentActionCount: Int {
        let since = Date().addingTimeInterval(-Self.agentWindow)
        return model.activity.filter { $0.actor == .mcp && $0.timestamp >= since }.count
    }
}

struct StatTile: View {
    let title: LocalizedStringKey
    let value: Int
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage).font(.caption).foregroundStyle(.secondary)
            Text("\(value)").font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}

struct ActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ActorBadge(actor: event.actor)
            Text(event.action.rawValue).font(.callout.monospaced()).foregroundStyle(.secondary)
            Text(event.target).font(.callout.weight(.medium)).lineLimit(1)
            if let detail = event.detail {
                Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !event.isSuccess {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).help(event.errorMessage ?? "")
            }
            Text(event.timestamp, style: .relative).font(.caption).foregroundStyle(.tertiary).monospacedDigit()
        }
    }
}

struct ActorBadge: View {
    let actor: ActivityActor

    var body: some View {
        Text(label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: .capsule)
            .foregroundStyle(color)
    }

    private var label: String {
        switch actor {
        case .mcp: "AGENT"
        case .cli: "CLI"
        case .gui: "GUI"
        }
    }

    private var color: Color {
        switch actor {
        case .mcp: .purple
        case .cli: .blue
        case .gui: .teal
        }
    }
}
