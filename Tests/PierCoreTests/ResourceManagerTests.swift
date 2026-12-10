import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("ResourceManager")
struct ResourceManagerTests {
    actor MemoryLog: ActivityLog {
        private(set) var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    private let containers = InMemoryContainerRuntime()
    private let resources = InMemoryResourceRuntime()
    private var manager: ResourceManager { ResourceManager(resources: resources, containers: containers) }

    @Test("ボリュームとネットワークの一覧に、それを使っているコンテナを添える")
    func listsUsage() async throws {
        try await resources.createVolume(name: "shop_db", labels: [:])
        try await resources.createVolume(name: "unused", labels: [:])
        try await resources.createNetwork(name: "backend", subnet: nil, isInternal: false, labels: [:])
        try await containers.create(ContainerSpec(id: "shop-db", image: "postgres", volumes: [VolumeMount(source: .named("shop_db"), target: "/data")]))
        try await containers.create(ContainerSpec(id: "offline", image: "alpine", isNetworkEnabled: false))

        let volumes = try await manager.volumes()
        let networks = try await manager.networks()

        #expect(volumes.map(\.name) == ["shop_db", "unused"])
        #expect(volumes.first { $0.name == "shop_db" }?.usedBy == ["shop-db"])
        #expect(volumes.first { $0.name == "unused" }?.usedBy == [])
        #expect(networks.first { $0.name == "default" }?.usedBy == ["shop-db"])
        #expect(networks.first { $0.name == "backend" }?.usedBy == [])
    }

    @Test("使用中のボリュームは消さず、使っているコンテナを示してエラーにする")
    func refusesToDeleteVolumeInUse() async throws {
        try await resources.createVolume(name: "shop_db", labels: [:])
        try await containers.create(ContainerSpec(id: "shop-db", image: "postgres", volumes: [VolumeMount(source: .named("shop_db"), target: "/data")]))

        await #expect(throws: ResourceError.inUse(name: "shop_db", containers: ["shop-db"])) {
            try await manager.deleteVolume(name: "shop_db")
        }
        #expect(try await resources.listVolumes().map(\.name) == ["shop_db"])

        try await containers.delete(id: "shop-db")
        try await manager.deleteVolume(name: "shop_db")
        #expect(try await resources.listVolumes().isEmpty)
    }

    @Test("組み込みのネットワークと使用中のネットワークは消さない")
    func refusesToDeleteBuiltinOrUsedNetwork() async throws {
        try await resources.createNetwork(name: "backend", subnet: "192.168.100.0/24", isInternal: false, labels: [:])

        await #expect(throws: ResourceError.builtinNetwork(name: "default")) {
            try await manager.deleteNetwork(name: "default")
        }
        try await manager.deleteNetwork(name: "backend")
        #expect(try await resources.listNetworks().map(\.name) == ["default"])
    }

    @Test("作成と削除を、コンテナの操作と区別できる種類で操作ログに残す")
    func recordsActivity() async throws {
        let log = MemoryLog()
        let recording = ActivityRecordingResourceRuntime(base: resources, log: log, actor: .gui)

        try await recording.createVolume(name: "data", labels: [:])
        try await recording.createNetwork(name: "backend", subnet: "192.168.100.0/24", isInternal: false, labels: [:])
        try await recording.deleteNetwork(name: "backend")
        await #expect(throws: (any Error).self) { try await recording.deleteVolume(name: "missing") }

        let events = await log.events
        #expect(events.map(\.action) == [.createVolume, .createNetwork, .deleteNetwork, .deleteVolume])
        #expect(events.map(\.target) == ["data", "backend", "backend", "missing"])
        #expect(events[1].detail == "192.168.100.0/24")
        #expect(events.map(\.isSuccess) == [true, true, true, false])
    }
}
