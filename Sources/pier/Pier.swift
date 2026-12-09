import ArgumentParser
import ComposeKit
import Foundation
import PierCore
import PierLocalization
import RuntimeKit
import RuntimeXPC

@main
struct Pier: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: String(localized: "A Compose-compatible tool for apple/container", bundle: .pierLocalized),
        subcommands: [Compose.self, MCPServe.self]
    )
}

struct Compose: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: String(localized: "Manage the services defined in compose.yaml", bundle: .pierLocalized),
        subcommands: [Up.self, Down.self, PS.self]
    )
}

struct ProjectOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: ArgumentHelp(String(localized: "Path to the Compose file (searched for in the current directory if omitted)", bundle: .pierLocalized)))
    var file: String?

    @Option(name: .shortAndLong, help: ArgumentHelp(String(localized: "Project name (defaults to the name of the directory containing the Compose file)", bundle: .pierLocalized)))
    var projectName: String?

    static let defaultFileNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]

    func resolveFileURL() throws -> URL {
        if let file {
            return URL(fileURLWithPath: file)
        }
        let currentDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates = Self.defaultFileNames.map { currentDirectory.appendingPathComponent($0) }
        guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw ValidationError(String(localized: "No Compose file found. Add one of \(Self.defaultFileNames.joined(separator: " / ")) or specify it with -f.", bundle: .pierLocalized))
        }
        return found
    }

    func resolveProjectName() throws -> String {
        let raw = try projectName ?? resolveFileURL().deletingLastPathComponent().lastPathComponent
        let normalized = ComposeOrchestrator.normalizeProjectName(raw)
        guard !normalized.isEmpty else {
            throw ValidationError(String(localized: "The project name \"\(raw)\" contains no usable characters (letters, digits, _, -). Specify one with -p.", bundle: .pierLocalized))
        }
        return normalized
    }

    func loadProject() throws -> ComposeProject {
        let fileURL = try resolveFileURL()
        let directory = fileURL.deletingLastPathComponent()
        return try ComposeParser.parse(String(contentsOf: fileURL, encoding: .utf8), environment: Self.interpolationEnvironment(directory: directory))
            .resolvingHostPaths(relativeTo: directory)
            .resolvingSocketMounts()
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
    case .created(let service, let id): print("✚ \(service)  " + String(localized: "created", bundle: .pierLocalized) + "  (\(id))")
    case .recreated(let service, let id): print("↻ \(service)  " + String(localized: "recreated because its configuration changed", bundle: .pierLocalized) + "  (\(id))")
    case .started(let service, let id): print("▶ \(service)  " + String(localized: "started", bundle: .pierLocalized) + "  (\(id))")
    case .alreadyRunning(let service, let id): print("• \(service)  " + String(localized: "already running, unchanged", bundle: .pierLocalized) + "  (\(id))")
    case .stopped(let id): print("■ \(id)  " + String(localized: "stopped", bundle: .pierLocalized))
    case .deleted(let id): print("✖ \(id)  " + String(localized: "deleted", bundle: .pierLocalized))
    case .built(let service, let tag): print("⚒ \(service)  " + String(localized: "built", bundle: .pierLocalized) + "  (\(tag))")
    case .waitingUntilHealthy(let service): print("… \(service)  " + String(localized: "waiting until healthy", bundle: .pierLocalized))
    case .healthy(let service): print("✔ \(service)  " + String(localized: "healthy", bundle: .pierLocalized))
    case .volumeInitialized(let volume): print("✚ \(volume)  " + String(localized: "volume initialized from the image", bundle: .pierLocalized))
    case .volumeInitializationFailed(let volume, let reason): print("⚠ \(volume)  " + String(localized: "could not initialize the volume from the image: \(reason)", bundle: .pierLocalized))
    case .networkCreated(let network): print("✚ \(network)  " + String(localized: "network created", bundle: .pierLocalized))
    case .networkDeleted(let network): print("✖ \(network)  " + String(localized: "network deleted", bundle: .pierLocalized))
    }
}

extension Compose {
    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: String(localized: "Create and start services in dependency order", bundle: .pierLocalized))
        @OptionGroup var options: ProjectOptions

        func run() async throws {
            let projectName = try options.resolveProjectName()
            let orchestrator = ComposeOrchestrator(runtime: makeCLIRuntime(), builder: ContainerCLIImageBuilder(), resources: makeCLIResourceRuntime())
            let project = try options.loadProject()
            try await orchestrator.up(project, projectName: projectName) { printEvent($0) }
        }
    }

    struct Down: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: String(localized: "Stop and delete the project's containers", bundle: .pierLocalized))
        @OptionGroup var options: ProjectOptions

        func run() async throws {
            let orchestrator = ComposeOrchestrator(runtime: makeCLIRuntime(), resources: makeCLIResourceRuntime())
            try await orchestrator.down(projectName: try options.resolveProjectName()) { printEvent($0) }
        }
    }

    struct PS: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "ps", abstract: String(localized: "List the project's containers", bundle: .pierLocalized))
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

func makeCLIResourceRuntime() -> any ResourceRuntime {
    ActivityRecordingResourceRuntime(base: XPCResourceRuntime(), log: FileActivityLog(), actor: .cli)
}

extension ComposeError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .missingImage(let service):
            String(localized: "Service \(service) has no image", bundle: .pierLocalized)
        case .invalidServiceName(let name):
            String(localized: "The service name \"\(name)\" is invalid. Use a name that starts with a letter or digit and contains only letters, digits, _, ., and -.", bundle: .pierLocalized)
        case .relativeHostPath(let service, let path):
            String(localized: "Could not make the mount source \(path) of service \(service) an absolute path", bundle: .pierLocalized)
        case .buildNotAllowed(let service):
            String(localized: "build is not allowed for service \(service) here", bundle: .pierLocalized)
        case .missingHealthcheck(let service, let dependent):
            String(localized: "\(dependent) waits for \(service) to become healthy, but \(service) has no healthcheck", bundle: .pierLocalized)
        case .unhealthy(let service):
            String(localized: "Service \(service) did not become healthy. Services that depend on it were not started.", bundle: .pierLocalized)
        case .sharedNamedVolume(let volume, let services):
            String(localized: "Volume \(volume) is shared by \(services.joined(separator: ", ")). In apple/container a named volume can be attached to only one container at a time, so give each service its own volume.", bundle: .pierLocalized)
        case .hostsUpdateFailed(let failures):
            String(localized: "Could not update /etc/hosts in \(failures.map { "\($0.containerID) (\($0.reason))" }.joined(separator: ", ")). These containers may still map service names to old IP addresses, and services in later stages were not started. Check the containers and run up again.", bundle: .pierLocalized)
        case .invalidNetworkName(let name):
            String(localized: "The network name \"\(name)\" is invalid. Use a name that starts with a letter or digit and contains only letters, digits, _, ., and -.", bundle: .pierLocalized)
        case .invalidNetworkAlias(let service, let alias):
            String(localized: "The network alias \"\(alias)\" of service \(service) is invalid. Use a name that starts with a letter or digit and contains only letters, digits, _, ., and -.", bundle: .pierLocalized)
        case .undefinedNetwork(let service, let network):
            String(localized: "Service \(service) uses network \(network), which is not defined under the top-level networks.", bundle: .pierLocalized)
        case .externalNetworkNotFound(let network):
            String(localized: "The external network \(network) does not exist. Create it with container network create \(network), or remove external: true.", bundle: .pierLocalized)
        case .networkNameConflict(let network):
            String(localized: "A network named \(network) already exists and was not created by this project. Remove or rename it, or use another project name.", bundle: .pierLocalized)
        case .tooManyNetworks(let count, let limit):
            String(localized: "The project needs \(count) networks, but at most \(limit) are allowed.", bundle: .pierLocalized)
        case .externalNetworkNotAllowed(let network):
            String(localized: "Attaching to the existing network \(network) (external: true) is not allowed here.", bundle: .pierLocalized)
        case .networkSettingsChanged(let network):
            String(localized: "Network \(network) already exists with a different internal setting. Run down, then up again to recreate it.", bundle: .pierLocalized)
        case .networkManagementUnavailable:
            String(localized: "Networks cannot be created here.", bundle: .pierLocalized)
        case .projectNotOwnedByAgent(let project):
            String(localized: "Project \(project) was not created by an agent, so an agent cannot change it without approval.", bundle: .pierLocalized)
        case .volumeNotAvailableToAgent(let volume):
            String(localized: "Volume \(volume) was not created by an agent for this project, so an agent cannot mount it.", bundle: .pierLocalized)
        }
    }
}
