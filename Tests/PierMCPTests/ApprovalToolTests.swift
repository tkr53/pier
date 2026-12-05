import Foundation
import MCP
import PierCore
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("承認が必要なツール")
struct ApprovalToolTests {
    actor RecordingApprover: ApprovalProvider {
        let decision: ApprovalDecision
        private(set) var requests: [ApprovalRequest] = []
        init(_ decision: ApprovalDecision) { self.decision = decision }
        func decide(_ request: ApprovalRequest) -> ApprovalDecision {
            requests.append(request)
            return decision
        }
    }

    @Test("ネットワーク有効のサンドボックスは、拒否されたら作らない")
    func deniedNetworkSandboxIsNotCreated() async throws {
        let runtime = InMemoryContainerRuntime()
        let approver = RecordingApprover(.denied(reason: "nope"))

        let result = await PierToolbox(runtime: runtime, approver: approver).call(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(result.isError == true)
        #expect(result.content.description.contains("nope"))
        #expect(await approver.requests.map(\.kind) == [.networkSandbox])
        #expect(try await runtime.list().isEmpty)
    }

    @Test("承認されれば作り、ネットワークなしなら確認しない")
    func approvedOrOfflineSandboxIsCreated() async throws {
        let runtime = InMemoryContainerRuntime()
        let approver = RecordingApprover(.approved)
        let toolbox = PierToolbox(runtime: runtime, approver: approver)

        let online = await toolbox.call(name: "sandbox_create", arguments: ["network": .bool(true)])
        let offline = await toolbox.call(name: "sandbox_create", arguments: [:])

        #expect(online.isError != true)
        #expect(offline.isError != true)
        #expect(await approver.requests.count == 1)
        #expect(try await runtime.list().count == 2)
    }

    @Test("承認の手段を渡さなければ、ネットワーク有効のサンドボックスは拒否する")
    func deniesByDefault() async throws {
        let runtime = InMemoryContainerRuntime()

        let result = await PierToolbox(runtime: runtime).call(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(result.isError == true)
        #expect(try await runtime.list().isEmpty)
    }

    @Test("Pierの管理外のコンテナのログだけ承認を求める")
    func unmanagedLogsNeedApproval() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "personal-db", image: "postgres"))
        try await runtime.create(ContainerSpec(id: "shop-web", image: "nginx", labels: [ComposeLabel.project: "shop"]))
        let approver = RecordingApprover(.denied(reason: "private"))
        let toolbox = PierToolbox(runtime: runtime, approver: approver)

        let unmanaged = await toolbox.call(name: "container_logs", arguments: ["id": .string("personal-db")])
        let managed = await toolbox.call(name: "container_logs", arguments: ["id": .string("shop-web")])

        #expect(unmanaged.isError == true)
        #expect(managed.isError != true)
        #expect(await approver.requests.map(\.kind) == [.readUnmanagedLogs])
    }

    /// 一覧の取得とログの取得の間にコンテナが作られた状況を再現するため、一覧にだけ出さない。
    actor ListHidingRuntime: ContainerRuntime {
        let inner = InMemoryContainerRuntime()
        private(set) var didReadLogs = false
        func list() async throws -> [ContainerSummary] { [] }
        func create(_ spec: ContainerSpec) async throws { try await inner.create(spec) }
        func start(id: String) async throws { try await inner.start(id: id) }
        func stop(id: String) async throws { try await inner.stop(id: id) }
        func delete(id: String) async throws { try await inner.delete(id: id) }
        func logs(id: String, tailLines: Int) async throws -> [String] {
            didReadLogs = true
            return try await inner.logs(id: id, tailLines: tailLines)
        }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult { try await inner.exec(id: id, command: command, timeout: timeout) }
        func writeFile(id: String, path: String, contents: Data) async throws { try await inner.writeFile(id: id, path: path, contents: contents) }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { try await inner.readFile(id: id, path: path, maxBytes: maxBytes) }
        func stats(id: String) async throws -> ContainerMetrics { try await inner.stats(id: id) }
    }

    @Test("一覧で見つからないコンテナは、承認を飛ばしてログを読むことはせず、見つからないエラーにする")
    func unlistedContainerLogsAreNotRead() async throws {
        let runtime = ListHidingRuntime()
        try await runtime.create(ContainerSpec(id: "personal-db", image: "postgres"))
        let approver = RecordingApprover(.approved)

        let result = await PierToolbox(runtime: runtime, approver: approver).call(name: "container_logs", arguments: ["id": .string("personal-db")])

        #expect(result.isError == true)
        #expect(await runtime.didReadLogs == false)
    }
}

@Suite("elicitation による承認")
struct ElicitationApprovalTests {
    private func connect(
        capabilities: Client.Capabilities,
        action: CreateElicitation.Result.Action?,
        responseDelay: Duration = .zero,
        timeout: Duration = .seconds(30)
    ) async throws -> (Client, Server, InMemoryContainerRuntime) {
        let runtime = InMemoryContainerRuntime()
        let reference = ServerReference()
        let toolbox = PierToolbox(runtime: runtime, approver: ElicitationApprovalProvider(server: reference, timeout: timeout))
        let server = await PierMCPServer.make(toolbox: toolbox)
        await reference.set(server)
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        try await server.start(transport: serverTransport)
        let client = Client(name: "pier-test", version: "0.0.0", capabilities: capabilities)
        if let action {
            await client.withElicitationHandler { _ in
                try await Task.sleep(for: responseDelay)
                return CreateElicitation.Result(action: action)
            }
        }
        _ = try await client.connect(transport: clientTransport)
        return (client, server, runtime)
    }

    @Test("クライアントで承認されたらネットワーク有効のサンドボックスを作る")
    func acceptedThroughClient() async throws {
        let (client, server, runtime) = try await connect(capabilities: .init(elicitation: .init(form: .init())), action: .accept)

        let (_, isError) = try await client.callTool(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(isError != true)
        #expect(try await runtime.list().count == 1)
        await client.disconnect()
        await server.stop()
    }

    @Test("クライアントで断られたら作らない")
    func declinedThroughClient() async throws {
        let (client, server, runtime) = try await connect(capabilities: .init(elicitation: .init(form: .init())), action: .decline)

        let (_, isError) = try await client.callTool(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(isError == true)
        #expect(try await runtime.list().isEmpty)
        await client.disconnect()
        await server.stop()
    }

    @Test("elicitationに対応していないクライアントでは、確認できないので拒否する")
    func unsupportedClientIsDenied() async throws {
        let (client, server, runtime) = try await connect(capabilities: .init(), action: nil)

        let (content, isError) = try await client.callTool(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(isError == true)
        #expect(String(describing: content).contains("Pier app"))
        #expect(try await runtime.list().isEmpty)
        await client.disconnect()
        await server.stop()
    }

    @Test("確認ダイアログに答えないまま時間が過ぎたら拒否する", .timeLimit(.minutes(1)))
    func timesOutWithoutAnswer() async throws {
        let (client, server, runtime) = try await connect(
            capabilities: .init(elicitation: .init(form: .init())),
            action: .accept,
            responseDelay: .seconds(3),
            timeout: .milliseconds(200)
        )

        let (content, isError) = try await client.callTool(name: "sandbox_create", arguments: ["network": .bool(true)])

        #expect(isError == true)
        #expect(String(describing: content).contains("timed out"))
        #expect(try await runtime.list().isEmpty)
        await client.disconnect()
        await server.stop()
    }
}
