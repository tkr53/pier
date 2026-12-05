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

    func composeSource() throws -> ComposeSource {
        switch (values["compose_yaml"]?.stringValue, values["compose_file"]?.stringValue) {
        case (let yaml?, nil):
            return ComposeSource(text: yaml, filePath: nil)
        case (nil, let path?):
            return ComposeSource(text: try ComposeFileReader.read(path), filePath: path)
        case (.some, .some):
            throw ToolFailure("Provide only one of compose_yaml or compose_file, not both.")
        case (nil, nil):
            throw ToolFailure("Missing required argument: provide compose_yaml or compose_file.")
        }
    }
}

struct ComposeSource {
    let text: String
    let filePath: String?
}

/// MCP経由ではエージェントが任意のパスを渡せるため、Composeファイルとして妥当なものだけを読む。
enum ComposeFileReader {
    static let allowedExtensions: Set<String> = ["yaml", "yml"]
    static let maxFileBytes = 1 << 20

    static func read(_ path: String) throws -> String {
        // シンボリックリンク経由で別のファイルを読ませないよう、解決後のパスで判定する
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard allowedExtensions.contains(url.pathExtension.lowercased()) else {
            throw ToolFailure("compose_file must be a .yaml or .yml file (got \(path)).")
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw ToolFailure("Could not read compose_file at \(path): \(error.localizedDescription)")
        }
        // 名前付きパイプやデバイスは読み終わらないことがあるため、通常ファイルだけを対象にする
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw ToolFailure("compose_file at \(path) is not a regular file.")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ToolFailure("Could not open compose_file at \(path): \(error.localizedDescription)")
        }
        defer { try? handle.close() }
        // 属性上のサイズは読み込み中に変わりうるので、実際に読む量で上限を判定する
        let data = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
        guard data.count <= maxFileBytes else {
            throw ToolFailure("compose_file at \(path) exceeds the \(maxFileBytes)-byte limit.")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ToolFailure("Could not read compose_file at \(path) as UTF-8 text.")
        }
        return text
    }
}

extension DecodingError {
    var keyPath: String {
        let context: Context
        switch self {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c): context = c
        @unknown default: return "unknown location"
        }
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? "the top level" : path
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
