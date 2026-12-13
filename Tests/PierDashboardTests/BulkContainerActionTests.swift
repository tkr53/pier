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

    private func makeComposeModel() async throws -> (DashboardModel, InMemoryContainerRuntime, MemoryLog) {
        let base = InMemoryContainerRuntime()
        let services: [(String, String?)] = [("web", "api"), ("api", "db"), ("db", nil)]
        for (service, dependency) in services {
            var labels = [ComposeLabel.project: "shop", ComposeLabel.service: service]
            labels[ComposeLabel.dependsOn] = dependency
            try await base.create(ContainerSpec(id: "shop-\(service)", image: "nginx", labels: labels))
        }
        try await base.create(ContainerSpec(id: "manual", image: "redis"))
        try await base.start(id: "manual")
        let log = MemoryLog()
        let model = DashboardModel(runtime: ActivityRecordingRuntime(base: base, log: log, actor: .gui), activityLog: log)
        await model.refresh()
        return (model, base, log)
    }

    @Test("止まっているものだけを依存先から順に起動する")
    func startsStoppedContainersInDependencyOrder() async throws {
        let (model, base, log) = try await makeComposeModel()

        await model.start(ids: ["shop-web", "shop-api", "shop-db", "manual"])

        #expect(try await base.list().allSatisfy { $0.status == .running })
        let startedOrder = await log.events.filter { $0.action == .start }.map(\.target)
        #expect(startedOrder == ["shop-db", "shop-api", "shop-web"])
        #expect(model.lastError == nil)
    }

    @Test("起動したら、そのプロジェクトの /etc/hosts を書き直す（1件の起動でも）")
    func refreshesHostsAfterStarting() async throws {
        let (model, base, _) = try await makeComposeModel()
        await model.start(ids: ["shop-db", "shop-api"])

        await model.stop(ids: ["shop-db"])
        await model.start(id: "shop-db")

        let dbAddress = try #require(try await base.list().first { $0.id == "shop-db" }?.ipv4Address)
        let hosts = String(decoding: try await base.readFile(id: "shop-api", path: "/etc/hosts", maxBytes: 1 << 16), as: UTF8.self)
        #expect(hosts.contains("\(dbAddress)") && hosts.contains("db"))
    }

    @Test("1件が失敗しても残りは続け、失敗を知らせる")
    func continuesAfterFailure() async throws {
        let (model, base, _) = try await makeModel(running: [], stopped: ["job"])

        await model.delete(ids: ["job", "ghost"])

        #expect(try await base.list().isEmpty)
        #expect(model.lastError?.contains("ghost") == true)
    }
}
