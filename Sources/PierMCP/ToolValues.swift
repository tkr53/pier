import Foundation
import MCP
import PierCore
import RuntimeKit

struct ToolArguments {
    private let values: [String: Value]

    init(_ values: [String: Value]) {
        self.values = values
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = values[key]?.stringValue, !value.isEmpty else {
            throw ToolFailure("Missing required argument \"\(key)\".")
        }
        return value
    }

    func int(_ key: String) -> Int? {
        values[key]?.intValue
    }

    func projectName() throws -> String {
        let raw = try requiredString("project")
        let normalized = ComposeOrchestrator.normalizeProjectName(raw)
        guard !normalized.isEmpty else {
            throw ToolFailure("Project name \"\(raw)\" has no usable characters. Use lowercase letters, digits, '_' or '-'.")
        }
        return normalized
    }

    func composeSource() throws -> String {
        switch (values["compose_yaml"]?.stringValue, values["compose_file"]?.stringValue) {
        case (let yaml?, nil):
            return yaml
        case (nil, let path?):
            do {
                return try String(contentsOfFile: path, encoding: .utf8)
            } catch {
                throw ToolFailure("Could not read compose_file at \(path): \(error.localizedDescription)")
            }
        case (.some, .some):
            throw ToolFailure("Provide only one of compose_yaml or compose_file, not both.")
        case (nil, nil):
            throw ToolFailure("Missing required argument: provide compose_yaml or compose_file.")
        }
    }
}

struct ContainerInfo: Codable {
    let id: String
    let project: String?
    let service: String?
    let status: String
    let image: String

    init(_ summary: ContainerSummary) {
        id = summary.id
        project = summary.labels[ComposeLabel.project]
        service = summary.labels[ComposeLabel.service]
        status = summary.status.rawValue
        image = summary.image
    }

    static func table(_ containers: [ContainerInfo]) -> String {
        guard !containers.isEmpty else { return "No containers." }
        return containers
            .map { "\($0.id)\t\($0.status)\t\($0.service ?? "-")\t\($0.image)" }
            .joined(separator: "\n")
    }
}

struct ContainerList: Codable {
    let containers: [ContainerInfo]
}

struct EventInfo: Codable {
    let action: String
    let container: String
    let service: String?

    init(_ event: ComposeEvent) {
        switch event {
        case .created(let service, let id): (action, container, self.service) = ("created", id, service)
        case .started(let service, let id): (action, container, self.service) = ("started", id, service)
        case .alreadyRunning(let service, let id): (action, container, self.service) = ("already_running", id, service)
        case .stopped(let id): (action, container, service) = ("stopped", id, nil)
        case .deleted(let id): (action, container, service) = ("deleted", id, nil)
        }
    }

    var summary: String { "\(action) \(container)" }
}

struct EventList: Codable {
    let events: [EventInfo]
}

/// TaskGroupの並列タスクから届くイベントを安全に集める。
actor EventRecorder {
    private(set) var events: [EventInfo] = []

    func record(_ event: ComposeEvent) {
        events.append(EventInfo(event))
    }
}
