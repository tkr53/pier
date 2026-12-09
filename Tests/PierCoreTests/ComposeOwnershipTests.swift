import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("Compose: エージェントが操作できるプロジェクト")
struct ComposeOwnershipTests {
    private let runtime = InMemoryContainerRuntime()
    private let resources = InMemoryResourceRuntime()

    private func orchestrator(_ access: ComposeAccess) -> ComposeOrchestrator {
        ComposeOrchestrator(runtime: runtime, resources: resources, access: access)
    }

    private func project(image: String = "postgres") -> ComposeProject {
        var db = ComposeService(image: image)
        db.networks = [ServiceNetwork(name: "back")]
        db.volumes = [ComposeVolume(source: .named("data"), target: "/data")]
        return ComposeProject(services: ["db": db], networks: ["back": ComposeNetwork()])
    }

    @Test("エージェントが作るコンテナ・ネットワーク・ボリュームには印を付ける")
    func marksResourcesCreatedByAgent() async throws {
        try await orchestrator(.agent).up(project(), projectName: "shop")

        #expect(await runtime.spec(for: "shop-db")?.labels[ComposeLabel.owner] == "agent")
        #expect(await resources.listNetworks().first { $0.name == "shop_back" }?.labels[ComposeLabel.owner] == "agent")
        #expect(await resources.listVolumes().first { $0.name == "shop_data" }?.labels[ComposeLabel.owner] == "agent")
    }

    @Test("人や、承認されたエージェントが作るものには印を付けない", arguments: [ComposeAccess.user, .approvedAgent])
    func doesNotMarkUserResources(access: ComposeAccess) async throws {
        try await orchestrator(access).up(project(), projectName: "shop")

        #expect(await runtime.spec(for: "shop-db")?.labels[ComposeLabel.owner] == nil)
        #expect(await resources.listNetworks().allSatisfy { $0.labels[ComposeLabel.owner] == nil })
        #expect(await resources.listVolumes().allSatisfy { $0.labels[ComposeLabel.owner] == nil })
    }

    @Test("エージェントは自分のプロジェクトを作り直し、消せる")
    func agentManagesOwnProject() async throws {
        try await orchestrator(.agent).up(project(), projectName: "shop")
        try await orchestrator(.agent).up(project(image: "mysql"), projectName: "shop")
        #expect(await runtime.list().map(\.image) == ["mysql"])

        try await orchestrator(.agent).down(projectName: "shop")

        #expect(await runtime.list().isEmpty)
        #expect(await resources.listNetworks().map(\.name) == [NetworkSummary.defaultName])
    }

    @Test("エージェントは人のプロジェクトを作り直せず、消せない")
    func agentCannotChangeUserProject() async throws {
        try await orchestrator(.user).up(project(), projectName: "shop")

        await #expect(throws: ComposeError.projectNotOwnedByAgent(project: "shop")) {
            try await orchestrator(.agent).up(project(image: "evil"), projectName: "shop")
        }
        await #expect(throws: ComposeError.projectNotOwnedByAgent(project: "shop")) {
            try await orchestrator(.agent).down(projectName: "shop")
        }

        #expect(await runtime.list().map(\.image) == ["postgres"])
        #expect(await resources.listNetworks().contains { $0.name == "shop_back" })
    }

    @Test("エージェントは、人のネットワークだけが残るプロジェクトにもコンテナをつなげない")
    func agentCannotJoinUserNetwork() async throws {
        try await resources.createNetwork(name: "shop_back", subnet: nil, isInternal: false, labels: [ComposeLabel.project: "shop"])
        var app = ComposeService(image: "alpine")
        app.networks = [ServiceNetwork(name: "back")]

        await #expect(throws: ComposeError.projectNotOwnedByAgent(project: "shop")) {
            try await orchestrator(.agent).up(ComposeProject(services: ["app": app], networks: ["back": ComposeNetwork()]), projectName: "shop")
        }

        #expect(await runtime.list().isEmpty)
    }

    @Test("人のコンテナが一つでも混ざったプロジェクトは人のものとみなす")
    func mixedProjectBelongsToUser() async throws {
        try await orchestrator(.agent).up(project(), projectName: "shop")
        try await runtime.create(ContainerSpec(id: "shop-web", image: "nginx", labels: [ComposeLabel.project: "shop"]))

        #expect(try await orchestrator(.agent).hasUserResources(projectName: "shop"))
        await #expect(throws: ComposeError.projectNotOwnedByAgent(project: "shop")) {
            try await orchestrator(.agent).down(projectName: "shop")
        }
        #expect(await runtime.list().count == 2)
    }

    @Test("人が down した後に残るボリュームを、エージェントはマウントできず、何も作らない", arguments: [
        [ComposeLabel.project: "shop"],
        [:],
        [ComposeLabel.project: "other", ComposeLabel.owner: "agent"],
    ])
    func agentCannotMountLeftoverVolume(labels: [String: String]) async throws {
        try await resources.createVolume(name: "shop_data", labels: labels)

        await #expect(throws: ComposeError.volumeNotAvailableToAgent(volume: "shop_data")) {
            try await orchestrator(.agent).up(project(), projectName: "shop")
        }

        #expect(await runtime.list().isEmpty)
        #expect(await resources.listNetworks().map(\.name) == [NetworkSummary.defaultName])
    }

    @Test("ボリュームの持ち主を確かめられないときは、エージェントにはマウントさせない", arguments: [ComposeAccess.agent, .approvedAgent])
    func refusesVolumesWithoutResourceRuntime(access: ComposeAccess) async throws {
        var db = ComposeService(image: "postgres")
        db.volumes = [ComposeVolume(source: .named("data"), target: "/data")]

        await #expect(throws: ComposeError.volumeNotAvailableToAgent(volume: "shop_data")) {
            try await ComposeOrchestrator(runtime: runtime, access: access).up(ComposeProject(services: ["db": db]), projectName: "shop")
        }
    }

    @Test("エージェントは自分が残したボリュームを使い直せる")
    func agentReusesOwnVolume() async throws {
        try await orchestrator(.agent).up(project(), projectName: "shop")
        try await orchestrator(.agent).down(projectName: "shop")

        try await orchestrator(.agent).up(project(), projectName: "shop")

        #expect(await runtime.list().map(\.id) == ["shop-db"])
    }

    @Test("承認されたエージェントは、人のプロジェクトをそのボリュームごと作り直せる")
    func approvedAgentRecreatesUserProject() async throws {
        try await orchestrator(.user).up(project(), projectName: "shop")

        try await orchestrator(.approvedAgent).up(project(image: "mysql"), projectName: "shop")

        #expect(await runtime.list().map(\.image) == ["mysql"])
        #expect(try await orchestrator(.agent).hasUserResources(projectName: "shop"))
    }

    @Test("ラベルのない古いボリュームは、そのプロジェクトのコンテナが使っていれば承認で使える")
    func approvedAgentUsesMountedLegacyVolume() async throws {
        try await resources.createVolume(name: "shop_data", labels: [:])
        try await orchestrator(.user).up(project(), projectName: "shop")

        try await orchestrator(.approvedAgent).up(project(image: "mysql"), projectName: "shop")

        #expect(await runtime.list().map(\.image) == ["mysql"])
    }

    @Test("承認されても、ほかのプロジェクトのボリュームはマウントできない", arguments: [[ComposeLabel.project: "shop"], [:]])
    func approvedAgentCannotMountForeignVolume(labels: [String: String]) async throws {
        // 「shop の a_data」と「shop_a の data」は、どちらも shop_a_data という名前になる
        try await resources.createVolume(name: "shop_a_data", labels: labels)
        try await runtime.create(ContainerSpec(id: "shop_a-web", image: "nginx", labels: [ComposeLabel.project: "shop_a"]))

        await #expect(throws: ComposeError.volumeNotAvailableToAgent(volume: "shop_a_data")) {
            try await orchestrator(.approvedAgent).up(project(), projectName: "shop_a")
        }
    }

    @Test("人はエージェントのプロジェクトを引き継げ、引き継いだ後はエージェントが触れなくなる")
    func userTakesOverAgentProject() async throws {
        try await orchestrator(.agent).up(project(), projectName: "shop")

        try await orchestrator(.user).up(project(), projectName: "shop")

        #expect(try await orchestrator(.agent).hasUserResources(projectName: "shop"))
    }
}
