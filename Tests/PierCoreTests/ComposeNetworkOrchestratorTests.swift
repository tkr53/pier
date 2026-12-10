import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("Compose: networks")
struct ComposeNetworkOrchestratorTests {
    /// front に web と api、back に api と db。api だけが両方につながる。
    private func frontBackProject() -> ComposeProject {
        var web = ComposeService(image: "nginx")
        web.networks = [ServiceNetwork(name: "front")]
        var api = ComposeService(image: "api")
        api.networks = [ServiceNetwork(name: "front"), ServiceNetwork(name: "back", aliases: ["backend"])]
        var db = ComposeService(image: "postgres")
        db.networks = [ServiceNetwork(name: "back")]
        return ComposeProject(
            services: ["web": web, "api": api, "db": db],
            networks: ["front": ComposeNetwork(), "back": ComposeNetwork(isInternal: true)]
        )
    }

    private func hosts(of id: String, in runtime: InMemoryContainerRuntime) async throws -> String {
        String(decoding: try await runtime.readFile(id: id, path: "/etc/hosts", maxBytes: 65_536), as: UTF8.self)
    }

    @Test("プロジェクト名を付けたネットワークを作り、サービスを書いたネットワークにつなぐ")
    func createsAndAttachesNetworks() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()

        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(frontBackProject(), projectName: "shop")

        let networks = Dictionary(uniqueKeysWithValues: try await resources.listNetworks().map { ($0.name, $0) })
        #expect(networks["shop_front"]?.labels[ComposeLabel.project] == "shop")
        #expect(networks["shop_back"]?.isInternal == true)
        #expect(networks["shop_front"]?.isInternal == false)
        #expect(await runtime.spec(for: "shop-api")?.networkNames == ["shop_front", "shop_back"])
        #expect(await runtime.spec(for: "shop-db")?.networkNames == ["shop_back"])
    }

    @Test("networks を書かないサービスはこれまでどおり default につなぎ、ネットワークは作らない")
    func keepsDefaultNetworkWhenUnspecified() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        let project = ComposeProject(services: ["db": ComposeService(image: "postgres")])

        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(project, projectName: "shop")

        #expect(await runtime.spec(for: "shop-db")?.networkNames == [])
        #expect(try await resources.listNetworks().map(\.name) == [NetworkSummary.defaultName])
    }

    @Test("サービスの networks に書いた default は組み込みの default ネットワークを指す")
    func mapsDefaultToBuiltinNetwork() async throws {
        let runtime = InMemoryContainerRuntime()
        var api = ComposeService(image: "api")
        api.networks = [ServiceNetwork(name: "default"), ServiceNetwork(name: "back")]
        let project = ComposeProject(services: ["api": api], networks: ["back": ComposeNetwork()])

        try await ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime()).up(project, projectName: "shop")

        #expect(await runtime.spec(for: "shop-api")?.networkNames == [NetworkSummary.defaultName, "shop_back"])
    }

    @Test("external のネットワークは作らずにその名前でつなぎ、なければ何も作らずに失敗する")
    func usesExternalNetwork() async throws {
        var api = ComposeService(image: "api")
        api.networks = [ServiceNetwork(name: "shared")]
        let project = ComposeProject(services: ["api": api], networks: ["shared": ComposeNetwork(externalName: "team-net")])

        let missingRuntime = InMemoryContainerRuntime()
        await #expect(throws: ComposeError.externalNetworkNotFound(network: "team-net")) {
            try await ComposeOrchestrator(runtime: missingRuntime, resources: InMemoryResourceRuntime()).up(project, projectName: "shop")
        }
        #expect(await missingRuntime.list().isEmpty)

        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        try await resources.createNetwork(name: "team-net", subnet: nil, isInternal: false, labels: [:])
        try await ComposeOrchestrator(runtime: runtime, resources: resources).up(project, projectName: "shop")

        #expect(await runtime.spec(for: "shop-api")?.networkNames == ["team-net"])
        #expect(try await resources.listNetworks().map(\.name) == [NetworkSummary.defaultName, "team-net"])
    }

    @Test("external を許さない設定では、既存のネットワークにつながずに何も作らず失敗する")
    func rejectsExternalNetworkWhenNotAllowed() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        try await resources.createNetwork(name: "team-net", subnet: nil, isInternal: false, labels: [:])
        var api = ComposeService(image: "api")
        api.networks = [ServiceNetwork(name: "shared")]
        let project = ComposeProject(services: ["api": api], networks: ["shared": ComposeNetwork(externalName: "team-net")])
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: resources, allowsExternalNetworks: false)

        await #expect(throws: ComposeError.externalNetworkNotAllowed(network: "team-net")) {
            try await orchestrator.up(project, projectName: "shop")
        }
        #expect(await runtime.list().isEmpty)
    }

    @Test("トップレベルにないネットワークを使うサービスがあれば、何も作らずに失敗する")
    func rejectsUndefinedNetwork() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        var api = ComposeService(image: "api")
        api.networks = [ServiceNetwork(name: "front")]

        await #expect(throws: ComposeError.undefinedNetwork(service: "api", network: "front")) {
            try await ComposeOrchestrator(runtime: runtime, resources: resources).up(ComposeProject(services: ["api": api]), projectName: "shop")
        }
        #expect(await runtime.list().isEmpty)
        #expect(try await resources.listNetworks().count == 1)
    }

    @Test("up し直すと自分のネットワークはそのまま使い、同じ名前の他人のネットワークがあれば失敗する")
    func reusesOwnNetworkAndRejectsForeignOne() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: resources)
        try await orchestrator.up(frontBackProject(), projectName: "shop")
        try await orchestrator.up(frontBackProject(), projectName: "shop")

        let otherResources = InMemoryResourceRuntime()
        try await otherResources.createNetwork(name: "shop_front", subnet: nil, isInternal: false, labels: [:])
        await #expect(throws: ComposeError.networkNameConflict(network: "shop_front")) {
            try await ComposeOrchestrator(runtime: InMemoryContainerRuntime(), resources: otherResources).up(frontBackProject(), projectName: "shop")
        }
    }

    @Test("既存の自分のネットワークと internal の指定が違えば、黙って使わずに失敗する")
    func rejectsInternalMismatch() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: resources)
        var project = frontBackProject()
        try await orchestrator.up(project, projectName: "shop")

        project.networks["front"] = ComposeNetwork(isInternal: true)

        await #expect(throws: ComposeError.networkSettingsChanged(network: "shop_front")) {
            try await orchestrator.up(project, projectName: "shop")
        }
    }

    @Test("/etc/hosts には同じネットワークにいるサービスだけを、共通のネットワーク上の IP と別名で書く")
    func writesHostsPerSharedNetwork() async throws {
        let runtime = InMemoryContainerRuntime()
        try await ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime()).up(frontBackProject(), projectName: "shop")
        let summaries = Dictionary(uniqueKeysWithValues: try await runtime.list().map { ($0.id, $0) })
        let apiFront = try #require(summaries["shop-api"]?.ipv4AddressesByNetwork["shop_front"])
        let apiBack = try #require(summaries["shop-api"]?.ipv4AddressesByNetwork["shop_back"])

        let web = try await hosts(of: "shop-web", in: runtime)
        #expect(web.contains("\(apiFront) api\n"))
        #expect(!web.contains(" db"))

        let db = try await hosts(of: "shop-db", in: runtime)
        #expect(db.contains("\(apiBack) api backend\n"))
        #expect(!db.contains(" web"))
    }

    @Test("ラベルの値には = を入れない（apple/container は --label を = で分け、値に = があると拒否する）")
    func keepsLabelValuesFreeOfEquals() async throws {
        let runtime = InMemoryContainerRuntime()
        try await ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime()).up(frontBackProject(), projectName: "shop")

        let labels = try #require(await runtime.spec(for: "shop-api")?.labels)
        #expect(labels[ComposeLabel.networkAliases] != nil)
        #expect(!labels.values.contains { $0.contains("=") })
    }

    @Test("down でプロジェクトが作ったネットワークだけを消し、external のものは残す")
    func deletesOwnNetworksOnDown() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        try await resources.createNetwork(name: "team-net", subnet: nil, isInternal: false, labels: [:])
        var project = frontBackProject()
        project.networks["shared"] = ComposeNetwork(externalName: "team-net")
        project.services["web"]?.networks.append(ServiceNetwork(name: "shared"))
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: resources)
        try await orchestrator.up(project, projectName: "shop")

        try await orchestrator.down(projectName: "shop")

        #expect(try await resources.listNetworks().map(\.name) == [NetworkSummary.defaultName, "team-net"])
    }

    @Test("作るネットワークが上限を超えたら、何も作らずに失敗する")
    func rejectsTooManyNetworks() async throws {
        let runtime = InMemoryContainerRuntime()
        let resources = InMemoryResourceRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: resources, maxNetworksPerProject: 1)

        await #expect(throws: ComposeError.tooManyNetworks(count: 2, limit: 1)) {
            try await orchestrator.up(frontBackProject(), projectName: "shop")
        }
        #expect(await runtime.list().isEmpty)
        #expect(try await resources.listNetworks().count == 1)
    }

    @Test("つなぐネットワークが変わったコンテナは作り直す")
    func recreatesWhenNetworksChange() async throws {
        let runtime = InMemoryContainerRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, resources: InMemoryResourceRuntime())
        var project = frontBackProject()
        try await orchestrator.up(project, projectName: "shop")

        project.services["web"]?.networks = [ServiceNetwork(name: "back")]
        var events: [ComposeEvent] = []
        let recorder = EventRecorder()
        try await orchestrator.up(project, projectName: "shop") { await recorder.append($0) }
        events = await recorder.events

        #expect(events.contains(.recreated(service: "web", containerID: "shop-web")))
        #expect(await runtime.spec(for: "shop-web")?.networkNames == ["shop_back"])
    }
}

private actor EventRecorder {
    private(set) var events: [ComposeEvent] = []
    func append(_ event: ComposeEvent) { events.append(event) }
}
