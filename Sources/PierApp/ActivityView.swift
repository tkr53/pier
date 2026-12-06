import PierCore
import PierDashboard
import SwiftUI

struct ActivityView: View {
    @Environment(DashboardModel.self) private var model
    @State private var actorFilter: ActivityActor?

    var body: some View {
        Table(filteredEvents) {
            TableColumn("Time") { Text($0.timestamp, format: .dateTime.hour().minute().second()).monospacedDigit() }
                .width(80)
            TableColumn("Actor") { ActorBadge(actor: $0.actor) }.width(70)
            TableColumn("Action") { Text($0.action.rawValue).monospaced() }.width(80)
            TableColumn("Target") { Text($0.target) }.width(min: 120, ideal: 160)
            TableColumn("Details") { event in
                Text(event.isSuccess ? event.detail ?? "" : event.errorMessage ?? String(localized: "Failed"))
                    .foregroundStyle(event.isSuccess ? Color.primary : Color.red)
                    .monospaced()
                    .help(event.detail ?? "")
            }
        }
        .toolbar {
            Picker("Actor", selection: $actorFilter) {
                Text("All").tag(ActivityActor?.none)
                Text("Agent").tag(ActivityActor?.some(.mcp))
                Text("CLI").tag(ActivityActor?.some(.cli))
                Text("GUI").tag(ActivityActor?.some(.gui))
            }
            .pickerStyle(.segmented)
        }
        .navigationTitle("Activity")
    }

    private var filteredEvents: [ActivityEvent] {
        guard let actorFilter else { return model.activity }
        return model.activity.filter { $0.actor == actorFilter }
    }
}
