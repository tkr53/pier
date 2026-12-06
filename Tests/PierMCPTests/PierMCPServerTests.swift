import MCP
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("PierMCPServer")
struct PierMCPServerTests {
    @Test("MCPクライアントからinitialize・ツール一覧・ツール呼び出しまで通る")
    func clientCanListAndCallTools() async throws {
        let runtime = InMemoryContainerRuntime()
        let server = await PierMCPServer.make(toolbox: PierToolbox(runtime: runtime))
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        try await server.start(transport: serverTransport)
        let client = Client(name: "pier-test", version: "0.0.0")

        let initializeResult = try await client.connect(transport: clientTransport)
        let (tools, _) = try await client.listTools()
        let (_, isError) = try await client.callTool(name: "compose_up", arguments: [
            "project": .string("demo"),
            "compose_yaml": .string("services:\n  web:\n    image: nginx\n"),
        ])

        #expect(initializeResult.serverInfo.name == "pier")
        #expect(tools.count == 13)
        #expect(isError != true)
        #expect(try await runtime.list().map(\.id) == ["demo-web"])

        await client.disconnect()
        await server.stop()
    }
}
