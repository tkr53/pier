import ComposeKit
import Foundation
import MCP
import PierCore
import RuntimeKit

/// PierCoreのアクションをMCPツールとして公開する。GUIのボタンとエージェントのツール呼び出しが同じCoreを通るようにするための層。
/// 失敗は例外にせず isError 付きの結果で返す。エージェントがメッセージを読んで自力で修正・再試行できるようにするため。
public struct PierToolbox: Sendable {
    private static let defaultLogTailLines = 100
    static let maxLogTailLines = 1000
    /// ネットワークごとに /24 を 1 つ使い、エージェントが作りすぎるとホストのアドレスの範囲を食いつぶすため。
    static let maxNetworksPerProject = 8

    let runtime: any ContainerRuntime
    let resources: (any ResourceRuntime)?
    private let orchestrator: ComposeOrchestrator
    /// 人のプロジェクトへの操作を、人が承認したときにだけ使う。
    private let approvedOrchestrator: ComposeOrchestrator
    let sandboxes: SandboxManager
    private let approver: any ApprovalProvider

    /// approver を省くと承認が必要な操作はすべて拒否する。渡し忘れで危険な操作が素通りしないようにするため。
    public init(runtime: any ContainerRuntime, resources: (any ResourceRuntime)? = nil, approver: any ApprovalProvider = ApprovalChain([])) {
        self.runtime = runtime
        self.resources = resources
        func makeOrchestrator(_ access: ComposeAccess) -> ComposeOrchestrator {
            ComposeOrchestrator(
                runtime: runtime, resources: resources, maxNetworksPerProject: Self.maxNetworksPerProject,
                allowsExternalNetworks: false, access: access
            )
        }
        self.orchestrator = makeOrchestrator(.agent)
        self.approvedOrchestrator = makeOrchestrator(.approvedAgent)
        self.sandboxes = SandboxManager(runtime: runtime)
        self.approver = approver
    }

    /// 明示的な承認以外はすべて止める。「確認できなかった」を通すと、承認者がいないときに素通りになるため。
    func requireApproval(_ request: ApprovalRequest) async throws {
        switch await approver.decide(request) {
        case .approved: return
        case .denied(let reason): throw ApprovalError.denied(reason: reason)
        case .unavailable: throw ApprovalError.denied(reason: ApprovalError.noApproverReason)
        }
    }

    public var tools: [Tool] { ToolCatalog.all + ResourceToolCatalog.all + SandboxToolCatalog.all }

    public func call(name: String, arguments: [String: Value]?) async -> CallTool.Result {
        let arguments = ToolArguments(arguments ?? [:])
        do {
            switch name {
            case ToolCatalog.listContainers: return try await listContainers()
            case ToolCatalog.composeUp: return try await composeUp(arguments)
            case ToolCatalog.composePs: return try await composePs(arguments)
            case ToolCatalog.composeDown: return try await composeDown(arguments)
            case ToolCatalog.containerLogs: return try await containerLogs(arguments)
            case _ where ResourceToolCatalog.names.contains(name): return try await callResourceTool(name: name)
            case _ where SandboxToolCatalog.names.contains(name): return try await callSandboxTool(name: name, arguments: arguments)
            default:
                throw ToolFailure("Unknown tool \"\(name)\". Available tools: \(tools.map(\.name).joined(separator: ", ")).")
            }
        } catch {
            return CallTool.Result(content: [.text(text: ToolFailure.describe(error), annotations: nil, _meta: nil)], isError: true)
        }
    }

    private func listContainers() async throws -> CallTool.Result {
        let containers = try await runtime.list().map(ContainerInfo.init)
        return try structuredResult(ContainerList(containers: containers), summary: ContainerInfo.table(containers))
    }

    private func composeUp(_ arguments: ToolArguments) async throws -> CallTool.Result {
        let projectName = try arguments.projectName()
        let project = try parseCompose(try arguments.composeSource())
        let orchestrator = try await authorizedOrchestrator(
            projectName: projectName, title: "Change a Compose project not created by an agent",
            detail: try await approvalDetail(up: project, projectName: projectName)
        )
        let recorder = EventRecorder()
        try await orchestrator.up(project, projectName: projectName) { await recorder.record($0) }
        let events = await recorder.events
        return try structuredResult(EventList(events: events), summary: events.map(\.summary).joined(separator: "\n"))
    }

    private func composePs(_ arguments: ToolArguments) async throws -> CallTool.Result {
        let containers = try await orchestrator.ps(projectName: try arguments.projectName()).map(ContainerInfo.init)
        return try structuredResult(ContainerList(containers: containers), summary: ContainerInfo.table(containers))
    }

    private func composeDown(_ arguments: ToolArguments) async throws -> CallTool.Result {
        let projectName = try arguments.projectName()
        let containerIDs = try await orchestrator.ps(projectName: projectName).map(\.id)
        let orchestrator = try await authorizedOrchestrator(
            projectName: projectName, title: "Delete a Compose project not created by an agent",
            detail: "compose_down \(projectName); containers: \(containerIDs.joined(separator: ", "))"
        )
        let recorder = EventRecorder()
        try await orchestrator.down(projectName: projectName) { await recorder.record($0) }
        let events = await recorder.events
        let summary = events.isEmpty ? "No containers found for this project." : events.map(\.summary).joined(separator: "\n")
        return try structuredResult(EventList(events: events), summary: summary)
    }

    /// エージェントが作ったプロジェクトでなければ、操作のたびに人の承認を得る。
    private func authorizedOrchestrator(projectName: String, title: String, detail: String) async throws -> ComposeOrchestrator {
        guard try await orchestrator.hasUserResources(projectName: projectName) else { return orchestrator }
        try await requireApproval(ApprovalRequest(kind: .modifyUserProject, title: title, detail: detail))
        return approvedOrchestrator
    }

    /// 長いと後ろが切り詰められるため、失うと困る既存のボリュームを先に書く。
    /// 新しいボリュームまで並べると、エージェントが長い名前を足して既存のものを画面の外へ押し出せる。
    private func approvalDetail(up project: ComposeProject, projectName: String) async throws -> String {
        let existingVolumes = Set(try await resources?.listVolumes().map(\.name) ?? [])
        let services = project.services.sorted { $0.key < $1.key }
        let volumes = Set(services.flatMap { $0.value.volumes }.compactMap { volume -> String? in
            guard case .named(let name) = volume.source else { return nil }
            return "\(projectName)_\(name)"
        }).intersection(existingVolumes)
        var parts = ["compose_up \(projectName)"]
        if !volumes.isEmpty { parts.append("existing volumes: \(volumes.sorted().joined(separator: ", "))") }
        parts.append("services: \(services.map { "\($0.key)=\($0.value.image ?? "-")" }.joined(separator: ", "))")
        return parts.joined(separator: "; ")
    }

    private func containerLogs(_ arguments: ToolArguments) async throws -> CallTool.Result {
        let requestedTail = arguments.int("tail") ?? Self.defaultLogTailLines
        guard requestedTail >= 1 else {
            throw ToolFailure("tail must be 1 or greater (got \(requestedTail)).")
        }
        let id = try arguments.requiredString("id")
        // compose やサンドボックスで Pier が作ったもの以外は利用者の私的なコンテナかもしれないので、読む前に確認する
        // 一覧にないまま logs に進むと、確認の直後に作られたコンテナを承認なしで読めてしまうため、ここで止める
        guard let container = try await runtime.list().first(where: { $0.id == id }) else {
            throw ContainerRuntimeError.notFound(id: id)
        }
        let isManagedByPier = container.labels[ComposeLabel.project] != nil || container.labels[SandboxLabel.sandbox] == "true"
        if !isManagedByPier {
            try await requireApproval(ApprovalRequest(
                kind: .readUnmanagedLogs,
                title: "Read logs of a container Pier does not manage",
                detail: id
            ))
        }
        let lines = try await runtime.logs(id: id, tailLines: min(requestedTail, Self.maxLogTailLines))
        return textResult(lines.joined(separator: "\n"))
    }

    private func parseCompose(_ source: ComposeSource) throws -> ComposeProject {
        do {
            return try ComposeParser.parse(source.text)
        } catch {
            guard let path = source.filePath else { throw error }
            // パーサーのエラー文には該当行の本文が入る。ファイル由来のときはエラーの型を問わず本文を返さず、位置だけを伝える
            let location = (error as? DecodingError)?.keyPath ?? "an unknown location"
            throw ToolFailure("compose_file at \(path) is not a valid compose file (problem at \(location)). Fix the YAML and retry.")
        }
    }

    func textResult(_ text: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)])
    }

    func structuredResult<Output: Codable>(_ output: Output, summary: String) throws -> CallTool.Result {
        try CallTool.Result(content: [.text(text: summary, annotations: nil, _meta: nil)], structuredContent: output)
    }
}

struct ToolFailure: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let failure as ToolFailure:
            return failure.message
        case ComposeError.missingImage(let service):
            return "Service \"\(service)\" has no image. Pier does not support build yet; set image to a registry reference such as docker.io/library/nginx:alpine."
        case ComposeError.invalidServiceName(let name):
            return "Service name \"\(name)\" is invalid. Use letters, digits, '_', '.' or '-', starting with a letter or digit."
        case StartupPlanError.unknownDependency(let service, let dependency):
            return "Service \"\(service)\" depends on \"\(dependency)\", which is not defined under services."
        case StartupPlanError.cyclicDependency(let services):
            return "depends_on forms a cycle among: \(services.joined(separator: ", ")). Remove one of the dependencies."
        case ContainerRuntimeError.notFound(let id):
            return "Container \"\(id)\" was not found. Call list_containers to see existing IDs."
        case SandboxError.notASandbox(let id):
            return "\"\(id)\" is not a sandbox. Sandbox tools only operate on containers created by sandbox_create."
        case SandboxError.emptyCommand:
            return "command must contain at least the executable, e.g. [\"ls\", \"-la\"]."
        case SandboxError.relativePath(let path):
            return "Path \"\(path)\" must be absolute, e.g. /work/\(path)."
        case SandboxError.fileTooLarge(let limit):
            return "File exceeds the \(limit)-byte limit."
        case ContainerRuntimeError.registryNotAllowed(let registry):
            return "Images from \(registry) are not allowed. Use an image from an allowed registry such as docker.io (e.g. python:3.13-alpine); the user can extend the list with PIER_ALLOWED_REGISTRIES."
        case ApprovalError.denied(let reason):
            return "Not approved: \(reason)"
        case ContainerRuntimeError.invalidVolume(let value):
            return "Volume field \(value) is invalid. Targets must be absolute paths without ':', ',' or whitespace; volume names may contain only letters, digits, '_', '.' and '-'."
        case ContainerRuntimeError.hostMountNotAllowed:
            return "Mounting host paths is not allowed for agents. Use a named volume (e.g. data:/data) or write files with sandbox_write_file."
        case ComposeError.buildNotAllowed(let service):
            return "Service \(service) uses build, which is not available to agents because it reads files from the host. Use a prebuilt image instead."
        case ComposeError.missingHealthcheck(let service, let dependent):
            return "Service \(dependent) waits for \(service) to be healthy, but \(service) has no healthcheck. Add one or use condition: service_started."
        case ComposeError.unhealthy(let service):
            return "Service \(service) did not become healthy. Check its logs with container_logs; services that depend on it were not started."
        case ComposeError.failedToComplete(let service, let exitCode):
            return "Service \(service) exited with code \(exitCode), so services that wait for it with service_completed_successfully were not started. Check its logs with container_logs."
        case ComposeError.completionTimedOut(let service):
            return "Service \(service) did not finish within 15 minutes, so services that wait for it were not started. It is still running; check its logs with container_logs."
        case ContainerRuntimeError.exitCodeUnavailable(let id):
            return "Could not read the exit code of \"\(id)\". It may have stopped before Pier began waiting; run compose_up again."
        case ComposeError.sharedNamedVolume(let volume, let services):
            return "Volume \(volume) is used by \(services.joined(separator: ", ")). Apple's container runtime can attach a named volume to only one running container; give each service its own volume."
        case ComposeError.relativeHostPath(let service, let path):
            return "Service \(service) mounts the relative host path \(path), which cannot be resolved here. Use a named volume instead."
        case ComposeError.hostsUpdateFailed(let failures):
            let list = failures.map { "\($0.containerID) (\($0.reason))" }.joined(separator: ", ")
            return "Could not update /etc/hosts in \(list). These containers may still map service names to old IP addresses, and services in later stages were not started. Check them with container_logs, then run compose_up again."
        case ComposeError.invalidNetworkName(let name):
            return "Network name \"\(name)\" is invalid. Use only letters, digits, '_', '.' and '-', starting with a letter or digit."
        case ComposeError.invalidNetworkAlias(let service, let alias):
            return "Alias \"\(alias)\" of service \(service) is invalid. Use only letters, digits, '_', '.' and '-', starting with a letter or digit."
        case ComposeError.undefinedNetwork(let service, let network):
            return "Service \(service) uses network \(network), which is not defined under the top-level networks. Add it there or remove it from the service."
        case ComposeError.externalNetworkNotFound(let network):
            return "External network \(network) does not exist. Ask the user to create it, or remove external: true so the project creates its own network."
        case ComposeError.networkNameConflict(let network):
            return "A network named \(network) already exists and does not belong to this project. Use another project name."
        case ComposeError.tooManyNetworks(let count, let limit):
            return "The project needs \(count) networks, but agents may create at most \(limit) per project. Merge networks that do not need to be separated."
        case ComposeError.externalNetworkNotAllowed(let network):
            return "Agents cannot attach containers to the existing network \(network) (external: true), because it may connect to containers the user keeps separate. Remove external: true so the project creates its own network."
        case ComposeError.networkSettingsChanged(let network):
            return "Network \(network) already exists with a different internal setting. Run compose_down for this project, then compose_up again to recreate it."
        case ComposeError.networkManagementUnavailable:
            return "Networks cannot be created here."
        case ComposeError.projectNotOwnedByAgent(let project):
            return "Project \(project) contains containers or networks that were not created by an agent, so it was left unchanged. Use another project name, or ask the user to change it."
        case ComposeError.volumeNotAvailableToAgent(let volume):
            return "Volume \(volume) already exists and was not created by an agent for this project, so it cannot be mounted. Use another volume or project name, or ask the user."
        case ContainerRuntimeError.notRunning(let id):
            return "Container \"\(id)\" is not running."
        case ContainerRuntimeError.fileNotFound(_, let path):
            return "File \(path) does not exist in the sandbox."
        case ContainerRuntimeError.alreadyExists(let id):
            return "Container \"\(id)\" already exists."
        case let decodingError as DecodingError:
            return "Could not parse the compose file: \(decodingError)"
        default:
            return "\(error)"
        }
    }
}
