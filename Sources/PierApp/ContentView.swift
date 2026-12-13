import PierDashboard
import RuntimeKit
import SwiftUI

enum SidebarItem: Hashable {
    case overview
    case activity
    case containers
    case volumes
    case networks
    case container(String)
}

struct ContentView: View {
    @Environment(DashboardModel.self) private var model
    @State private var selection: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    Label("Overview", systemImage: "gauge.with.dots.needle.33percent").tag(SidebarItem.overview)
                    Label("Activity", systemImage: "list.bullet.rectangle").tag(SidebarItem.activity)
                    Label("Containers", systemImage: "shippingbox").tag(SidebarItem.containers)
                    Label("Volumes", systemImage: "externaldrive").tag(SidebarItem.volumes)
                    Label("Networks", systemImage: "network").tag(SidebarItem.networks)
                }
                ForEach(model.groups.projects) { project in
                    Section("Compose: \(project.name)") { containerRows(project.containers) }
                }
                if !model.groups.sandboxes.isEmpty {
                    Section("Sandboxes") { containerRows(model.groups.sandboxes) }
                }
                if !model.groups.others.isEmpty {
                    Section("Other") { containerRows(model.groups.others) }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            Group {
                switch selection {
                case .activity: ActivityView()
                case .containers: ContainersView(sidebarSelection: $selection)
                case .volumes: VolumesView()
                case .networks: NetworksView()
                case .container(let id): ContainerDetailView(containerID: id)
                case .overview, nil: OverviewView(selection: $selection)
                }
            }
            // 分割ビュー全体に付けるとサイドバーの項目にかぶさるため、詳細側の上端に置く
            .safeAreaInset(edge: .top) { ApprovalBanner() }
        }
        .safeAreaInset(edge: .bottom) { ErrorBanner() }
    }

    private func containerRows(_ containers: [ContainerSummary]) -> some View {
        ForEach(containers, id: \.id) { container in
            HStack {
                StatusDot(status: container.status)
                Text(container.id).lineLimit(1)
            }
            .tag(SidebarItem.container(container.id))
        }
    }
}

struct StatusDot: View {
    let status: ContainerStatus

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(status.rawValue)
    }

    private var color: Color {
        switch status {
        case .running: .green
        case .stopping: .orange
        case .stopped: .secondary
        case .unknown: .red
        }
    }
}

struct ErrorBanner: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        if let message = model.lastError {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .lineLimit(2)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.red.gradient)
        }
    }
}
