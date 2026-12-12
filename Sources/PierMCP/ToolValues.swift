import Foundation
import MCP
import PierCore
import RuntimeKit

struct ToolArguments {
    private let values: [String: Value]

    init(_ values: [String: Value]) {
        self.values = values
    }

    func requiredString(_ key: String, allowEmpty: Bool = false) throws -> String {
        guard let value = values[key]?.stringValue, allowEmpty || !value.isEmpty else {
            throw ToolFailure("Missing required argument \"\(key)\".")
        }
        return value
    }

    func string(_ key: String) -> String? {
        values[key]?.stringValue
    }

    func bool(_ key: String) -> Bool? {
        values[key]?.boolValue
    }

    func requiredStringArray(_ key: String) throws -> [String] {
        guard let items = values[key]?.arrayValue else {
            throw ToolFailure("\"\(key)\" must be an array of strings, e.g. [\"ls\", \"-la\"].")
        }
        return try items.map { item in
            guard let string = item.stringValue else {
                throw ToolFailure("Every element of \"\(key)\" must be a string.")
            }
            return string
        }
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
        // 種別の確認と読み込みの間にパイプ等へ差し替えられないよう、先に開いてから開いた記述子を検査する。
        // O_NONBLOCK は書き手のいない名前付きパイプの open で待たされないため、O_NOFOLLOW は解決後のパスをリンクに差し替えられないため。
        // デバイス等は open するだけで副作用がありうるため、開く前にも種別を確かめる（開いた後の fstat と二段構え）
        var pathStatus = stat()
        guard lstat(url.path, &pathStatus) == 0, (pathStatus.st_mode & S_IFMT) == S_IFREG else {
            throw ToolFailure("compose_file at \(path) is not a regular file.")
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw ToolFailure("Could not open compose_file at \(path): \(String(cString: strerror(errno))).")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            throw ToolFailure("compose_file at \(path) is not a regular file.")
        }
        let data: Data
        do {
            // 属性上のサイズは読み込み中に変わりうるので、実際に読む量で上限を判定する
            data = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
        } catch {
            throw ToolFailure("Could not read compose_file at \(path).")
        }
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
    var message: String?

    init(_ event: ComposeEvent) {
        switch event {
        case .created(let service, let id): (action, container, self.service) = ("created", id, service)
        case .recreated(let service, let id): (action, container, self.service) = ("recreated", id, service)
        case .started(let service, let id): (action, container, self.service) = ("started", id, service)
        case .alreadyRunning(let service, let id): (action, container, self.service) = ("already_running", id, service)
        case .stopped(let id): (action, container, service) = ("stopped", id, nil)
        case .deleted(let id): (action, container, service) = ("deleted", id, nil)
        case .built(let service, let tag): (action, container, self.service) = ("built", tag, service)
        case .waitingUntilHealthy(let service): (action, container, self.service) = ("waiting_until_healthy", service, service)
        case .healthy(let service): (action, container, self.service) = ("healthy", service, service)
        case .waitingUntilCompleted(let service): (action, container, self.service) = ("waiting_until_completed", service, service)
        case .completed(let service): (action, container, self.service) = ("completed", service, service)
        case .volumeInitialized(let volume): (action, container, service) = ("volume_initialized", volume, nil)
        case .volumeInitializationFailed(let volume, let reason):
            (action, container, service) = ("volume_initialization_failed", volume, nil)
            message = reason
        case .networkCreated(let network): (action, container, service) = ("network_created", network, nil)
        case .networkDeleted(let network): (action, container, service) = ("network_deleted", network, nil)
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
