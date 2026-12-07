import PierCore
import PierDashboard
import SwiftUI

struct VolumesView: View {
    @Environment(DashboardModel.self) private var model
    @State private var selection: VolumeInfo.ID?
    @State private var isCreating = false
    @State private var deleting: VolumeInfo?

    var body: some View {
        VStack(spacing: 0) {
            Table(model.volumes, selection: $selection) {
                TableColumn("Name") { Text($0.name).monospaced() }.width(min: 160, ideal: 240)
                TableColumn("Used by") { UsageText(containers: $0.usedBy) }
                TableColumn("Used") { volume in
                    Text(Self.formatBytes(volume.summary.usedBytes)).monospacedDigit()
                }
                .width(90)
                TableColumn("Created") { Text($0.summary.createdAt, format: .dateTime.year().month().day().hour().minute()) }.width(140)
            }
            .contextMenu(forSelectionType: VolumeInfo.ID.self) { ids in
                if let volume = model.volumes.first(where: { ids.contains($0.id) }) {
                    Button("Delete", role: .destructive) { deleting = volume }
                }
            }
            if let volume = model.volumes.first(where: { $0.id == selection }) {
                Divider()
                ResourceDetail(usedBy: volume.usedBy, labels: volume.summary.labels) {
                    LabeledContent("Driver", value: volume.summary.driver)
                    LabeledContent("Capacity", value: Self.formatBytes(volume.summary.capacityBytes))
                }
            }
        }
        .toolbar {
            Button("Delete", systemImage: "trash") {
                deleting = model.volumes.first { $0.id == selection }
            }
            .disabled(selection == nil)
            Button("New Volume", systemImage: "plus") { isCreating = true }
        }
        .sheet(isPresented: $isCreating) {
            CreateResourceSheet(title: "New Volume", showsSubnet: false) { name, _ in await model.createVolume(name: name) }
        }
        .confirmationDialog(Text("Delete \(deleting?.name ?? "")?"), isPresented: isConfirmingDelete, presenting: deleting) { volume in
            Button("Delete", role: .destructive) { Task { await model.deleteVolume(name: volume.name) } }
        } message: { _ in
            Text("The data in the volume will be lost. This cannot be undone.")
        }
        .navigationTitle("Volumes")
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private static func formatBytes(_ bytes: UInt64?) -> String {
        bytes.map { $0.formatted(.byteCount(style: .binary)) } ?? "-"
    }
}

struct NetworksView: View {
    @Environment(DashboardModel.self) private var model
    @State private var selection: NetworkInfo.ID?
    @State private var isCreating = false
    @State private var deleting: NetworkInfo?

    var body: some View {
        VStack(spacing: 0) {
            Table(model.networks, selection: $selection) {
                TableColumn("Name") { network in
                    HStack {
                        Text(network.name).monospaced()
                        if network.summary.isBuiltin {
                            Text("Built-in").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .width(min: 140, ideal: 200)
                TableColumn("Subnet") { Text($0.summary.ipv4Subnet ?? "-").monospaced() }.width(130)
                TableColumn("Used by") { UsageText(containers: $0.usedBy) }
                TableColumn("Created") { Text($0.summary.createdAt, format: .dateTime.year().month().day().hour().minute()) }.width(140)
            }
            .contextMenu(forSelectionType: NetworkInfo.ID.self) { ids in
                if let network = model.networks.first(where: { ids.contains($0.id) }), !network.summary.isBuiltin {
                    Button("Delete", role: .destructive) { deleting = network }
                }
            }
            if let network = model.networks.first(where: { $0.id == selection }) {
                Divider()
                ResourceDetail(usedBy: network.usedBy, labels: network.summary.labels) {
                    LabeledContent("Gateway", value: network.summary.ipv4Gateway ?? "-")
                }
            }
        }
        .toolbar {
            Button("Delete", systemImage: "trash") {
                deleting = model.networks.first { $0.id == selection }
            }
            .disabled(selectedNetwork.map { $0.summary.isBuiltin } ?? true)
            .help(selectedNetwork?.summary.isBuiltin == true ? LocalizedStringKey("The built-in network cannot be deleted") : "")
            Button("New Network", systemImage: "plus") { isCreating = true }
        }
        .sheet(isPresented: $isCreating) {
            CreateResourceSheet(title: "New Network", showsSubnet: true) { name, subnet in
                await model.createNetwork(name: name, subnet: subnet)
            }
        }
        .confirmationDialog(Text("Delete \(deleting?.name ?? "")?"), isPresented: isConfirmingDelete, presenting: deleting) { network in
            Button("Delete", role: .destructive) { Task { await model.deleteNetwork(name: network.name) } }
        }
        .navigationTitle("Networks")
    }

    private var selectedNetwork: NetworkInfo? {
        model.networks.first { $0.id == selection }
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}

private struct UsageText: View {
    let containers: [String]

    var body: some View {
        if containers.isEmpty {
            Text("Unused").foregroundStyle(.secondary)
        } else {
            Text(containers.joined(separator: ", ")).lineLimit(1).truncationMode(.tail).help(containers.joined(separator: "\n"))
        }
    }
}

private struct ResourceDetail<Extra: View>: View {
    let usedBy: [String]
    let labels: [String: String]
    @ViewBuilder let extra: Extra

    var body: some View {
        Form {
            extra
            LabeledContent("Used by") {
                Text(usedBy.isEmpty ? String(localized: "Unused") : usedBy.joined(separator: "\n")).textSelection(.enabled)
            }
            LabeledContent("Labels") {
                Text(labels.isEmpty ? "-" : labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: 220)
    }
}

/// 作成に失敗したらシートを閉じずに残し、理由はウィンドウ下部のエラー表示に出す。
private struct CreateResourceSheet: View {
    let title: LocalizedStringKey
    let showsSubnet: Bool
    let create: (_ name: String, _ subnet: String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var subnet = ""
    @State private var isWorking = false

    var body: some View {
        Form {
            TextField("Name", text: $name)
            if showsSubnet {
                TextField("Subnet (optional)", text: $subnet, prompt: Text(verbatim: "192.168.100.0/24"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    isWorking = true
                    Task {
                        if await create(name, subnet) { dismiss() }
                        isWorking = false
                    }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
    }
}
