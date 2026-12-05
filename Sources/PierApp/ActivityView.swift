import PierCore
import PierDashboard
import SwiftUI

struct ActivityView: View {
    @Environment(DashboardModel.self) private var model
    @State private var actorFilter: ActivityActor?

    var body: some View {
        Table(filteredEvents) {
            TableColumn("時刻") { Text($0.timestamp, format: .dateTime.hour().minute().second()).monospacedDigit() }
                .width(80)
            TableColumn("操作者") { ActorBadge(actor: $0.actor) }.width(70)
            TableColumn("操作") { Text($0.action.rawValue).monospaced() }.width(80)
            TableColumn("対象") { Text($0.target) }.width(min: 120, ideal: 160)
            TableColumn("詳細") { event in
                Text(event.isSuccess ? event.detail ?? "" : event.errorMessage ?? "失敗")
                    .foregroundStyle(event.isSuccess ? Color.primary : Color.red)
                    .monospaced()
                    .help(event.detail ?? "")
            }
        }
        .toolbar {
            Picker("操作者", selection: $actorFilter) {
                Text("すべて").tag(ActivityActor?.none)
                Text("エージェント").tag(ActivityActor?.some(.mcp))
                Text("CLI").tag(ActivityActor?.some(.cli))
                Text("GUI").tag(ActivityActor?.some(.gui))
            }
            .pickerStyle(.segmented)
        }
        .navigationTitle("操作ログ")
    }

    private var filteredEvents: [ActivityEvent] {
        guard let actorFilter else { return model.activity }
        return model.activity.filter { $0.actor == actorFilter }
    }
}
