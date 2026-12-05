import ArgumentParser
import MCP
import PierMCP
import Foundation
import PierCore
import RuntimeXPC

struct MCPServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "AI エージェント向けの MCP サーバーを stdio で起動する"
    )

    func run() async throws {
        // stdout は JSON-RPC 専用。ここで print すると通信が壊れるため、診断出力は stderr に限る
        let server = await PierMCPServer.make(toolbox: PierToolbox(
            runtime: XPCContainerRuntime(),
            allowedSandboxRegistries: Self.allowedSandboxRegistries()
        ))
        try await server.start(transport: StdioTransport())
        await server.waitUntilCompleted()
    }

    private static func allowedSandboxRegistries() -> Set<String> {
        guard let configured = ProcessInfo.processInfo.environment["PIER_SANDBOX_REGISTRIES"] else {
            return SandboxManager.defaultAllowedRegistries
        }
        return Set(configured.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}
