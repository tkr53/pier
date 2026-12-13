import PierCore
import PierDashboard
import RuntimeKit
import SwiftUI

struct ContainersView: View {
    @Environment(DashboardModel.self) private var model
    @Binding var sidebarSelection: SidebarItem?
    @State private var selection: Set<ContainerSummary.ID> = []
    @State private var deleting: Set<ContainerSummary.ID> = []

    var body: some View {
        Table(model.groups.all, selection: $selection) {
            TableColumn("Name") { container in
                HStack {
                    StatusDot(status: container.status)
                    Text(container.id).monospaced()
                }
            }
            .width(min: 180, ideal: 260)
            TableColumn("Status") { Text($0.status.rawValue).foregroundStyle(.secondary) }.width(80)
            TableColumn("Group") { Text(groupName(of: $0)) }.width(min: 100, ideal: 160)
            TableColumn("Image") { Text($0.image).monospaced().foregroundStyle(.secondary) }
        }
        .contextMenu(forSelectionType: ContainerSummary.ID.self) { ids in
            actionButtons(for: ids)
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first {
                sidebarSelection = .container(id)
            }
        }
        .toolbar {
            actionButtons(for: selection)
        }
        .confirmationDialog(Text("Delete \(deleting.count) containers?"), isPresented: isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                let ids = deleting
                Task { await model.delete(ids: ids) }
            }
        } message: {
            Text(deleteMessage)
        }
        .onChange(of: model.groups.all.map(\.id)) { _, ids in
            // 消えたコンテナを選んだままにすると、ボタンの件数が実際と食い違うため
            selection.formIntersection(ids)
        }
        .navigationTitle("Containers")
    }

    @ViewBuilder
    private func actionButtons(for ids: Set<ContainerSummary.ID>) -> some View {
        Button("Stop", systemImage: "stop.fill") {
            Task { await model.stop(ids: ids) }
        }
        .disabled(runningCount(in: ids) == 0)
        Button("Delete", systemImage: "trash", role: .destructive) {
            deleting = ids
        }
        .disabled(ids.isEmpty)
    }

    private var deleteMessage: String {
        let running = runningCount(in: deleting)
        guard running > 0 else { return String(localized: "This cannot be undone.") }
        return String(localized: "\(running) running containers will be stopped first. This cannot be undone.")
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })
    }

    private func runningCount(in ids: Set<ContainerSummary.ID>) -> Int {
        model.groups.all.filter { ids.contains($0.id) && $0.status == .running }.count
    }

    private func groupName(of container: ContainerSummary) -> String {
        if let project = container.labels[ComposeLabel.project] { return "Compose: \(project)" }
        if container.labels[SandboxLabel.sandbox] == "true" { return String(localized: "Sandboxes") }
        return String(localized: "Other")
    }
}
