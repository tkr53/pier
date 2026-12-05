import ComposeKit

/// Compose の build を実行する手段。エージェント（MCP）には渡さないことで、ホストのファイルを読み込むビルドを人の操作に限る。
public protocol ImageBuilder: Sendable {
    func build(_ build: ComposeBuild, tag: String) async throws
}
