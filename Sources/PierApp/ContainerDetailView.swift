import Charts
import PierCore
import PierDashboard
import RuntimeKit
import SwiftUI

struct ContainerDetailView: View {
    private static let logTailLines = 200

    @Environment(DashboardModel.self) private var model
    let containerID: String
    @State private var logLines: [String] = []
    @State private var isConfirmingDelete = false

    var body: some View {
        if let container = model.groups.all.first(where: { $0.id == containerID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(container)
                    if container.status == .running {
                        MetricsCharts(points: model.histories[containerID]?.points ?? [])
                    }
                    logsSection
                }
                .padding(20)
            }
            .navigationTitle(container.id)
            .task(id: containerID) { await reloadLogs() }
        } else {
            ContentUnavailableView("コンテナが見つかりません", systemImage: "shippingbox", description: Text("削除された可能性があります"))
        }
    }

    private func header(_ container: ContainerSummary) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    StatusDot(status: container.status)
                    Text(container.status.rawValue).foregroundStyle(.secondary)
                }
                Text(container.image).font(.callout.monospaced()).textSelection(.enabled)
                if let service = container.labels[ComposeLabel.service] {
                    Text("サービス: \(service)").font(.caption).foregroundStyle(.secondary)
                }
                if container.labels[SandboxLabel.sandbox] == "true" {
                    let isNetworkEnabled = container.labels[SandboxLabel.networkEnabled] == "true"
                    Label(isNetworkEnabled ? "ネットワーク有効" : "ネットワーク遮断",
                          systemImage: isNetworkEnabled ? "network" : "network.slash")
                        .font(.caption).foregroundStyle(isNetworkEnabled ? .orange : .secondary)
                    if let expiresAt = SandboxInfo(container).expiresAt {
                        Label {
                            Text("自動削除まで ") + Text(expiresAt, style: .relative)
                        } icon: {
                            Image(systemName: "timer")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            HStack {
                if model.isPending(id: containerID) {
                    ProgressView().controlSize(.small)
                }
                if container.status == .running {
                    Button("停止", systemImage: "stop.fill") { Task { await model.stop(id: containerID) } }
                } else {
                    Button("起動", systemImage: "play.fill") { Task { await model.start(id: containerID) } }
                }
                Button("削除", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                    .disabled(container.status == .running)
                    .help(container.status == .running ? "停止してから削除してください" : "")
            }
            .disabled(model.isPending(id: containerID))
        }
        .confirmationDialog("\(containerID) を削除しますか？", isPresented: $isConfirmingDelete) {
            Button("削除", role: .destructive) { Task { await model.delete(id: containerID) } }
        } message: {
            Text("コンテナは元に戻せません。")
        }
    }

    private var logsSection: some View {
        GroupBox {
            ScrollView([.vertical, .horizontal]) {
                Text(logLines.isEmpty ? "（ログなし）" : logLines.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160, maxHeight: 320)
        } label: {
            HStack {
                Text("ログ（末尾 \(Self.logTailLines) 行）")
                Spacer()
                Button("再読み込み", systemImage: "arrow.clockwise") { Task { await reloadLogs() } }
                    .labelStyle(.iconOnly)
            }
        }
    }

    private func reloadLogs() async {
        logLines = await model.logs(for: containerID, tailLines: Self.logTailLines)
    }
}

struct MetricsCharts: View {
    private static let bytesPerMebibyte = 1_048_576.0

    let points: [MetricsPoint]

    var body: some View {
        HStack(spacing: 12) {
            GroupBox("CPU（コア）") {
                Chart(points.filter { $0.cpuCores != nil }) { point in
                    LineMark(x: .value("時刻", point.timestamp), y: .value("CPU", point.cpuCores ?? 0))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: true))
                .frame(height: 140)
                latestValue(points.last?.cpuCores.map { String(format: "%.2f コア", $0) })
            }
            GroupBox("メモリ（MiB）") {
                Chart(points.filter { $0.memoryBytes != nil }) { point in
                    AreaMark(x: .value("時刻", point.timestamp), y: .value("メモリ", mebibytes(point.memoryBytes)))
                        .foregroundStyle(.teal.opacity(0.35))
                    LineMark(x: .value("時刻", point.timestamp), y: .value("メモリ", mebibytes(point.memoryBytes)))
                        .foregroundStyle(.teal)
                }
                .frame(height: 140)
                latestValue(points.last?.memoryBytes.map { String(format: "%.0f MiB", mebibytes($0)) })
            }
        }
    }

    private func mebibytes(_ bytes: UInt64?) -> Double {
        Double(bytes ?? 0) / Self.bytesPerMebibyte
    }

    private func latestValue(_ text: String?) -> some View {
        Text(text ?? "計測中…").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
