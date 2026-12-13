import Foundation
import PierCore
import RuntimeKit
import Testing
@testable import PierDashboard

@Suite("コンテナのまとめての操作")
@MainActor
struct BulkContainerActionTests {
    actor MemoryLog: ActivityLog {
        var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    private func makeModel(running: [String], stopped: [String]) async throws -> (DashboardModel, InMemoryContainerRuntime, MemoryLog) {
        let base = InMemoryContainerRuntime()
        for id in running + stopped {
            try await base.create(ContainerSpec(id: id, image: "nginx"))
        }
        for id in running {
            try await base.start(id: id)
        }
        let log = MemoryLog()
        let model = DashboardModel(runtime: ActivityRecordingRuntime(base: base, log: log, actor: .gui), activityLog: log)
        await model.refresh()
        return (model, base, log)
    }

    @Test("選んだうち実行中のものだけを止め、選んでいないものは触らない")
    func stopsSelectedRunningContainers() async throws {
        let (model, base, log) = try await makeModel(running: ["web", "db", "cache"], stopped: ["job"])

        await model.stop(ids: ["web", "db", "job"])

        let statuses = Dictionary(uniqueKeysWithValues: try await base.list().map { ($0.id, $0.status) })
        #expect(statuses == ["web": .stopped, "db": .stopped, "cache": .running, "job": .stopped])
        #expect(Set(await log.events.filter { $0.action == .stop }.map(\.target)) == ["web", "db"])
    }

    @Test("実行中のものは止めてから消す")
    func deletesRunningContainersAfterStopping() async throws {
        let (model, base, log) = try await makeModel(running: ["web"], stopped: ["job"])

        await model.delete(ids: ["web", "job"])

        #expect(try await base.list().isEmpty)
        let webActions = await log.events.filter { $0.target == "web" }.map(\.action)
        #expect(webActions.suffix(2) == [.stop, .delete])
        #expect(model.groups.all.isEmpty)
    }

    @Test("1件が失敗しても残りは続け、失敗を知らせる")
    func continuesAfterFailure() async throws {
        let (model, base, _) = try await makeModel(running: [], stopped: ["job"])

        await model.delete(ids: ["job", "ghost"])

        #expect(try await base.list().isEmpty)
        #expect(model.lastError?.contains("ghost") == true)
    }
}
