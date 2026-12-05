import ComposeKit
import Foundation
import MCP
import PierCore
import RuntimeKit

/// PierCoreのアクションをMCPツールとして公開する。GUIのボタンとエージェントのツール呼び出しが同じCoreを通るようにするための層。
/// 失敗は例外にせず isError 付きの結果で返す。エージェントがメッセージを読んで自力で修正・再試行できるようにするため。
public struct PierToolbox: Sendable {
    private static let defaultLogTailLines = 100

    private let runtime: any ContainerRuntime
    private let orchestrator: ComposeOrchestrator

    public init(runtime: any ContainerRuntime) {
        self.runtime = runtime
        self.orchestrator = ComposeOrchestrator(runtime: runtime)
    }

    public var tools: [Tool] { ToolCatalog.all }

    public func call(name: String, arguments: [String: Value]?) async -> CallTool.Result {
        let arguments = ToolArguments(arguments ?? [:])
        do {
            switch name {
            case ToolCatalog.listContainers: return try await listContainers()
            case ToolCatalog.composeUp: return try await composeUp(arguments)
            case ToolCatalog.composePs: return try await composePs(arguments)
            case ToolCatalog.composeDown: return try await composeDown(arguments)
            case ToolCatalog.containerLogs: return try await containerLogs(arguments)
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
        let project = try ComposeParser.parse(try arguments.composeSource())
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
        let recorder = EventRecorder()
        try await orchestrator.down(projectName: try arguments.projectName()) { await recorder.record($0) }
        let events = await recorder.events
        let summary = events.isEmpty ? "No containers found for this project." : events.map(\.summary).joined(separator: "\n")
        return try structuredResult(EventList(events: events), summary: summary)
    }

    private func containerLogs(_ arguments: ToolArguments) async throws -> CallTool.Result {
        let lines = try await runtime.logs(
            id: try arguments.requiredString("id"),
            tailLines: arguments.int("tail") ?? Self.defaultLogTailLines
        )
        return CallTool.Result(content: [.text(text: lines.joined(separator: "\n"), annotations: nil, _meta: nil)])
    }

    private func structuredResult<Output: Codable>(_ output: Output, summary: String) throws -> CallTool.Result {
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
        case ContainerRuntimeError.alreadyExists(let id):
            return "Container \"\(id)\" already exists."
        case let decodingError as DecodingError:
            return "Could not parse the compose file: \(decodingError)"
        default:
            return "\(error)"
        }
    }
}
