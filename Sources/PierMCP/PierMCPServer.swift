import MCP

public enum PierMCPServer {
    public static let version = "0.1.0"

    /// 通信経路（stdio / インメモリ）に依存しない形でサーバーを組み立てる。開始は呼び出し側が transport を選んで行う。
    public static func make(toolbox: PierToolbox) async -> Server {
        let server = Server(
            name: "pier",
            version: version,
            instructions: """
            Pier manages Linux containers on this Mac through Apple's container runtime. \
            Each container runs in its own lightweight VM. Use compose_up to start a stack, \
            compose_ps or list_containers to inspect it, container_logs to debug, and compose_down to tear it down.
            """,
            capabilities: .init(tools: .init(listChanged: false)),
            // 既定では未対応のクライアントにも elicitation を送ってしまい、応答のないまま待ち続けることがある
            configuration: .strict
        )
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: toolbox.tools)
        }
        await server.withMethodHandler(CallTool.self) { params in
            await toolbox.call(name: params.name, arguments: params.arguments)
        }
        return server
    }
}
