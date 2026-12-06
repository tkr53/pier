import ArgumentParser
import ComposeKit
import Foundation
import PierCore
import RuntimeKit
import RuntimeXPC

@main
struct Pier: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "apple/container 向けの Compose 互換ツール",
        subcommands: [Compose.self, MCPServe.self]
    )
}

struct Compose: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "compose.yaml に定義したサービスを操作する",
        subcommands: [Up.self, Down.self, PS.self]
    )
}

struct ProjectOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Compose ファイルのパス（省略時はカレントディレクトリから探す）")
    var file: String?

    @Option(name: .shortAndLong, help: "プロジェクト名（省略時は Compose ファイルのあるディレクトリ名）")
    var projectName: String?

    static let defaultFileNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]

    func resolveFileURL() throws -> URL {
        if let file {
            return URL(fileURLWithPath: file)
        }
        let currentDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates = Self.defaultFileNames.map { currentDirectory.appendingPathComponent($0) }
        guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw ValidationError("Compose ファイルが見つかりません。\(Self.defaultFileNames.joined(separator: " / ")) を置くか -f で指定してください")
        }
        return found
    }

    func resolveProjectName() throws -> String {
        let raw = try projectName ?? resolveFileURL().deletingLastPathComponent().lastPathComponent
        let normalized = ComposeOrchestrator.normalizeProjectName(raw)
        guard !normalized.isEmpty else {
            throw ValidationError("プロジェクト名 \"\(raw)\" は使える文字（英数字・_・-）を含みません。-p で指定してください")
        }
        return normalized
    }

    func loadProject() throws -> ComposeProject {
        let fileURL = try resolveFileURL()
        let directory = fileURL.deletingLastPathComponent()
        return try ComposeParser.parse(String(contentsOf: fileURL, encoding: .utf8), environment: Self.interpolationEnvironment(directory: directory))
            .resolvingHostPaths(relativeTo: directory)
    }

    /// Compose と同じく、シェルの環境変数を .env より優先する。
    private static func interpolationEnvironment(directory: URL) throws -> [String: String] {
        let dotEnvURL = directory.appendingPathComponent(".env")
        let dotEnv = FileManager.default.fileExists(atPath: dotEnvURL.path)
            ? DotEnv.parse(try String(contentsOf: dotEnvURL, encoding: .utf8))
            : [:]
        return dotEnv.merging(ProcessInfo.processInfo.environment) { _, shell in shell }
    }
}

func printEvent(_ event: ComposeEvent) {
    switch event {
    case .created(let service, let id): print("✚ \(service)  作成  (\(id))")
    case .recreated(let service, let id): print("↻ \(service)  設定の変更により作り直し  (\(id))")
    case .started(let service, let id): print("▶ \(service)  起動  (\(id))")
    case .alreadyRunning(let service, let id): print("• \(service)  実行中のため変更なし  (\(id))")
    case .stopped(let id): print("■ \(id)  停止")
    case .deleted(let id): print("✖ \(id)  削除")
    case .built(let service, let tag): print("⚒ \(service)  ビルド  (\(tag))")
    case .waitingUntilHealthy(let service): print("… \(service)  正常になるまで待機")
    case .healthy(let service): print("✔ \(service)  正常")
    }
}

extension Compose {
    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "依存順にサービスを作成・起動する")
        @OptionGroup var options: ProjectOptions

        func run() async throws {
            let projectName = try options.resolveProjectName()
            let orchestrator = ComposeOrchestrator(runtime: makeCLIRuntime(), builder: ContainerCLIImageBuilder())
            let project = try options.loadProject()
            try project.validateNoSocketMounts()
            try await orchestrator.up(project, projectName: projectName) { printEvent($0) }
        }
    }

    struct Down: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "プロジェクトのコンテナを停止・削除する")
        @OptionGroup var options: ProjectOptions

        func run() async throws {
            let orchestrator = ComposeOrchestrator(runtime: makeCLIRuntime())
            try await orchestrator.down(projectName: try options.resolveProjectName()) { printEvent($0) }
        }
    }

    struct PS: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "ps", abstract: "プロジェクトのコンテナ一覧を表示する")
        @OptionGroup var options: ProjectOptions

        func run() async throws {
            let orchestrator = ComposeOrchestrator(runtime: makeCLIRuntime())
            let containers = try await orchestrator.ps(projectName: try options.resolveProjectName())
            let header = ["SERVICE", "CONTAINER", "STATUS", "IMAGE"]
            let rows = containers.map { [$0.labels[ComposeLabel.service] ?? "-", $0.id, $0.status.rawValue, $0.image] }
            let widths = header.indices.map { column in ([header] + rows).map { $0[column].count }.max() ?? 0 }
            for row in [header] + rows {
                print(zip(row, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }.joined(separator: "  "))
            }
        }
    }
}

/// 人が操作した記録もエージェントの操作と同じログに流し、GUIで並べて見られるようにする。
func makeCLIRuntime() -> any ContainerRuntime {
    ActivityRecordingRuntime(base: XPCContainerRuntime(), log: FileActivityLog(), actor: .cli)
}

extension ComposeError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .missingImage(let service):
            "サービス \(service) に image がありません"
        case .invalidServiceName(let name):
            "サービス名 \"\(name)\" は使えません（英数字で始まり、英数字・_・.・- だけを含む名前にしてください）"
        case .relativeHostPath(let service, let path):
            "サービス \(service) のマウント元 \(path) を絶対パスにできませんでした"
        case .buildNotAllowed(let service):
            "サービス \(service) の build はこの経路では使えません"
        case .missingHealthcheck(let service, let dependent):
            "\(dependent) は \(service) が正常になるのを待ちますが、\(service) に healthcheck がありません"
        case .unhealthy(let service):
            "サービス \(service) が正常になりませんでした。これに依存するサービスは起動していません"
        case .sharedNamedVolume(let volume, let services):
            "ボリューム \(volume) を \(services.joined(separator: "・")) が共有しています。apple/container の名前付きボリュームは同時に1つのコンテナにしか接続できないため、サービスごとに分けてください"
        }
    }
}
