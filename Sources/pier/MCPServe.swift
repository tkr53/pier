import ArgumentParser
import MCP
import PierMCP
import Foundation
import PierCore
import RuntimeKit
import RuntimeXPC

struct MCPServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "AI エージェント向けの MCP サーバーを stdio で起動する"
    )

    func run() async throws {
        // stdout は JSON-RPC 専用。ここで print すると通信が壊れるため、診断出力は stderr に限る
        let runtime = ActivityRecordingRuntime(
            base: RegistryPolicyRuntime(
                base: HostMountPolicyRuntime(base: XPCContainerRuntime()),
                allowedRegistries: Self.allowedRegistries(),
                resolver: XPCRegistryResolver()
            ),
            log: FileActivityLog(),
            actor: .mcp
        )
        let server = await PierMCPServer.make(toolbox: PierToolbox(runtime: runtime))
        try await server.start(transport: StdioTransport())
        await server.waitUntilCompleted()
    }

    private static let defaultAllowedRegistries: Set<String> = ["docker.io"]

    /// エージェントがイメージ名で外部へ情報を送れないよう、取得元を限定する。人が使う pier compose には掛けない。
    private static func allowedRegistries() -> Set<String> {
        let registries = ProcessInfo.processInfo.environment["PIER_ALLOWED_REGISTRIES"].map { configured in
            configured.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } ?? Array(defaultAllowedRegistries)
        return Set(registries.map(XPCRegistryResolver.canonicalRegistry))
    }
}
