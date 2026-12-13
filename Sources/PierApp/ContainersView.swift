import PierCore
import PierDashboard
import RuntimeKit
import SwiftUI

struct ContainersView: View {
    @Environment(DashboardModel.self) private var model
    @Binding var sidebarSelection: SidebarItem?
    @State private var selection: Set<ContainerSummary.ID> = []
    @State private var deleting: Set<ContainerSummary.ID> = []

    @State private var collapsedSections: Set<ContainerSection.ID> = []

    var body: some View {
        Table(of: ContainerSummary.self, selection: $selection) {
            TableColumn("Name") { container in
                HStack {
                    StatusDot(status: container.status)
                    Text(container.id).monospaced()
                }
            }
            .width(min: 180, ideal: 280)
            TableColumn("Status") { Text($0.status.rawValue).foregroundStyle(.secondary) }.width(80)
            TableColumn("Image") { Text($0.image).monospaced().foregroundStyle(.secondary) }
        } rows: {
            ForEach(model.groups.sections) { section in
                Section {
                    if !collapsedSections.contains(section.id) {
                        ForEach(section.containers) { TableRow($0) }
                    }
                } header: {
                    sectionHeader(section)
                }
            }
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

    private func sectionHeader(_ section: ContainerSection) -> some View {
        let isCollapsed = collapsedSections.contains(section.id)
        let runningIDs = Set(section.containers.filter { $0.status == .running }.map(\.id))
        let stoppedIDs = Set(section.containers.map(\.id)).subtracting(runningIDs)
        return HStack {
            Button {
                if isCollapsed {
                    collapsedSections.remove(section.id)
                } else {
                    collapsedSections.insert(section.id)
                }
            } label: {
                Label {
                    Text(title(of: section.kind))
                    + Text(" · \(section.runningCount)/\(section.containers.count) running").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                }
            }
            .buttonStyle(.plain)
            Spacer()
            if case .project = section.kind {
                Button("Start Project") { Task { await model.start(ids: stoppedIDs) } }
                    .controlSize(.small)
                    .disabled(stoppedIDs.isEmpty)
                Button("Stop Project") { Task { await model.stop(ids: runningIDs) } }
                    .controlSize(.small)
                    .disabled(runningIDs.isEmpty)
            }
        }
    }

    private func title(of kind: ContainerSection.Kind) -> String {
        switch kind {
        case .project(let name): "Compose: \(name)"
        case .sandboxes: String(localized: "Sandboxes")
        case .others: String(localized: "Other")
        }
    }

    @ViewBuilder
    private func actionButtons(for ids: Set<ContainerSummary.ID>) -> some View {
        Button("Start", systemImage: "play.fill") {
            Task { await model.start(ids: ids) }
        }
        .disabled(runningCount(in: ids) == selectedCount(in: ids))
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

    private func selectedCount(in ids: Set<ContainerSummary.ID>) -> Int {
        model.groups.all.filter { ids.contains($0.id) }.count
    }

    private func runningCount(in ids: Set<ContainerSummary.ID>) -> Int {
        model.groups.all.filter { ids.contains($0.id) && $0.status == .running }.count
    }
}
