import Foundation
import MCP
import PierCore
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("人のプロジェクトへのエージェントの操作")
struct ComposeOwnershipToolTests {
    actor RecordingApprover: ApprovalProvider {
        let decision: ApprovalDecision
        private(set) var requests: [ApprovalRequest] = []
        init(_ decision: ApprovalDecision) { self.decision = decision }
        func decide(_ request: ApprovalRequest) -> ApprovalDecision {
            requests.append(request)
            return decision
        }
    }

    private let runtime = InMemoryContainerRuntime()
    private let resources = InMemoryResourceRuntime()

    private func toolbox(_ approver: RecordingApprover) -> PierToolbox {
        PierToolbox(runtime: runtime, resources: resources, approver: approver)
    }

    private func up(image: String = "postgres") -> [String: Value] {
        ["project": .string("shop"), "compose_yaml": .string("""
        services:
          db:
            image: \(image)
            volumes: ["data:/data"]
        volumes:
          data:
        """)]
    }

    private let down: [String: Value] = ["project": .string("shop")]

    private func createUserProject() async throws {
        try await resources.createVolume(name: "shop_data", labels: [ComposeLabel.project: "shop"])
        var spec = ContainerSpec(id: "shop-db", image: "postgres", labels: [
            ComposeLabel.project: "shop", ComposeLabel.service: "db", ComposeLabel.configHash: "by-user",
        ])
        spec.volumes = [VolumeMount(source: .named("shop_data"), target: "/data")]
        try await runtime.create(spec)
        try await runtime.start(id: "shop-db")
    }

    @Test("自分が作ったプロジェクトなら、承認を求めずに作り直し・削除できる")
    func ownProjectNeedsNoApproval() async throws {
        let approver = RecordingApprover(.denied(reason: "nope"))
        let toolbox = toolbox(approver)

        let first = await toolbox.call(name: "compose_up", arguments: up())
        let second = await toolbox.call(name: "compose_up", arguments: up(image: "mysql"))
        let last = await toolbox.call(name: "compose_down", arguments: down)

        #expect([first, second, last].allSatisfy { $0.isError != true })
        #expect(await approver.requests.isEmpty)
        #expect(await runtime.list().isEmpty)
    }

    @Test("人のプロジェクトは、承認されなければ作り直しも削除もしない")
    func deniedOperationsLeaveUserProjectUntouched() async throws {
        try await createUserProject()
        let approver = RecordingApprover(.denied(reason: "nope"))
        let toolbox = toolbox(approver)

        let upResult = await toolbox.call(name: "compose_up", arguments: up(image: "evil"))
        let downResult = await toolbox.call(name: "compose_down", arguments: down)

        #expect(upResult.isError == true)
        #expect(downResult.isError == true)
        #expect(await approver.requests.map(\.kind) == [.modifyUserProject, .modifyUserProject])
        #expect(await runtime.list().map(\.image) == ["postgres"])
        #expect(await runtime.list().map(\.status) == [.running])
    }

    @Test("承認は操作のたびに求め、何をするか・使うボリュームとイメージを見せる")
    func asksForEveryOperation() async throws {
        try await createUserProject()
        let approver = RecordingApprover(.approved)
        let toolbox = toolbox(approver)

        let first = await toolbox.call(name: "compose_up", arguments: up(image: "mysql"))
        let second = await toolbox.call(name: "compose_up", arguments: up(image: "mysql"))
        let last = await toolbox.call(name: "compose_down", arguments: down)

        #expect([first, second, last].allSatisfy { $0.isError != true })
        let details = await approver.requests.map(\.detail)
        #expect(details.count == 3)
        #expect(details.first?.contains("compose_up shop") == true)
        #expect(details.first?.contains("shop_data") == true)
        #expect(details.first?.contains("db=mysql") == true)
        #expect(details.last?.contains("compose_down shop") == true)
        #expect(details.last?.contains("shop-db") == true)
        #expect(await runtime.list().isEmpty)
    }

    @Test("長い名前の新しいボリュームを足しても、既存のボリュームが承認画面から押し出されない")
    func paddingDoesNotHideExistingVolume() async throws {
        try await createUserProject()
        let approver = RecordingApprover(.denied(reason: "nope"))
        let padding = String(repeating: "a", count: ApprovalRequest.maxDetailLength)

        _ = await toolbox(approver).call(name: "compose_up", arguments: ["project": .string("shop"), "compose_yaml": .string("""
        services:
          db:
            image: evil
            volumes: ["\(padding):/pad", "data:/data"]
        """)])

        #expect(await approver.requests.first?.detail.contains("shop_data") == true)
    }

    @Test("人が残したボリュームは、承認を求めずに断る")
    func leftoverVolumeIsRefused() async throws {
        try await resources.createVolume(name: "shop_data", labels: [ComposeLabel.project: "shop"])
        let approver = RecordingApprover(.approved)

        let result = await toolbox(approver).call(name: "compose_up", arguments: up())

        #expect(result.isError == true)
        #expect(result.content.description.contains("shop_data"))
        #expect(await approver.requests.isEmpty)
        #expect(await runtime.list().isEmpty)
    }

    @Test("compose_ps は読むだけなので、人のプロジェクトでも承認を求めない")
    func psNeedsNoApproval() async throws {
        try await createUserProject()
        let approver = RecordingApprover(.denied(reason: "nope"))

        let result = await toolbox(approver).call(name: "compose_ps", arguments: down)

        #expect(result.isError != true)
        #expect(await approver.requests.isEmpty)
    }
}
