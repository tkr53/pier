import Foundation
import RuntimeKit

public enum ActivityActor: String, Codable, Sendable, CaseIterable {
    case cli, mcp, gui
}

public enum ActivityAction: String, Codable, Sendable {
    case create, start, stop, delete, exec
    case writeFile = "write_file"
    case readFile = "read_file"
    case approve, deny
    // コンテナの操作と同じ create・delete にすると、名前の重なるコンテナの起動履歴と混ざるため分ける
    case createVolume = "create_volume"
    case deleteVolume = "delete_volume"
    case createNetwork = "create_network"
    case deleteNetwork = "delete_network"
    case updateHosts = "update_hosts"
}

public struct ActivityEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var actor: ActivityActor
    public var action: ActivityAction
    public var target: String
    public var detail: String?
    public var isSuccess: Bool
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        actor: ActivityActor,
        action: ActivityAction,
        target: String,
        detail: String? = nil,
        isSuccess: Bool = true,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.actor = actor
        self.action = action
        self.target = target
        self.detail = detail
        self.isSuccess = isSuccess
        self.errorMessage = errorMessage
    }
}

public protocol ActivityLog: Sendable {
    func append(_ event: ActivityEvent) async
    func recent(limit: Int) async throws -> [ActivityEvent]
}

/// 複数プロセス（GUI・pier mcp・pier compose）が同じファイルに追記する。1行1イベントのJSONLにしているのは、
/// O_APPENDの書き込みが行単位で混ざらず、読む側も末尾から必要な行だけ読めるため。
public actor FileActivityLog: ActivityLog {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pier", isDirectory: true)
            .appendingPathComponent("activity.jsonl")
    }

    private let url: URL
    private let maxFileBytes: Int
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(url: URL = FileActivityLog.defaultURL, maxFileBytes: Int = 5 << 20) {
        self.url = url
        self.maxFileBytes = maxFileBytes
    }

    /// ログの失敗で本来の操作を失敗させないため例外は投げず、理由を標準エラーに出す。
    public func append(_ event: ActivityEvent) {
        do {
            var line = try encoder.encode(event)
            line.append(UInt8(ascii: "\n"))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try rotateIfNeeded(adding: line.count)
            try appendLine(line)
        } catch {
            FileHandle.standardError.write(Data("pier: failed to write activity log at \(url.path): \(error)\n".utf8))
        }
    }

    public func recent(limit: Int) throws -> [ActivityEvent] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try LogTailReader.lastLines(of: handle, count: limit)
            .compactMap { try? decoder.decode(ActivityEvent.self, from: Data($0.utf8)) }
    }

    private func rotateIfNeeded(adding byteCount: Int) throws {
        let currentSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard currentSize + byteCount > maxFileBytes, currentSize > 0 else { return }
        let rotatedURL = URL(fileURLWithPath: url.path + ".1")
        try? FileManager.default.removeItem(at: rotatedURL)
        try FileManager.default.moveItem(at: url, to: rotatedURL)
    }

    private func appendLine(_ line: Data) throws {
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: line)
    }
}

/// 状態を変える操作だけを記録する。読み取りまで記録するとGUIのポーリングでログが埋まるため。
public struct ActivityRecordingRuntime: ContainerRuntime {
    private static let maxCommandDetailLength = 200

    private let base: any ContainerRuntime
    private let log: any ActivityLog
    private let actor: ActivityActor

    public init(base: any ContainerRuntime, log: any ActivityLog, actor: ActivityActor) {
        self.base = base
        self.log = log
        self.actor = actor
    }

    public func list() async throws -> [ContainerSummary] { try await base.list() }

    public func create(_ spec: ContainerSpec) async throws {
        try await record(.create, target: spec.id, detail: spec.image) { try await base.create(spec) }
    }

    public func start(id: String) async throws {
        try await record(.start, target: id) { try await base.start(id: id) }
    }

    public func stop(id: String) async throws {
        try await record(.stop, target: id) { try await base.stop(id: id) }
    }

    public func delete(id: String) async throws {
        try await record(.delete, target: id) { try await base.delete(id: id) }
    }

    public func logs(id: String, tailLines: Int) async throws -> [String] {
        try await base.logs(id: id, tailLines: tailLines)
    }

    public func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
        let commandText = String(CommandRedactor.redact(command).joined(separator: " ").prefix(Self.maxCommandDetailLength))
        do {
            let result = try await base.exec(id: id, command: command, timeout: timeout)
            let outcome = result.isTimedOut ? "timed out" : "exit \(result.exitCode)"
            await log.append(ActivityEvent(actor: actor, action: .exec, target: id, detail: "\(commandText) → \(outcome)"))
            return result
        } catch {
            await log.append(ActivityEvent(actor: actor, action: .exec, target: id, detail: commandText, isSuccess: false, errorMessage: "\(error)"))
            throw error
        }
    }

    public func writeFile(id: String, path: String, contents: Data) async throws {
        // ファイルの中身は秘密を含みうるので、パスとサイズだけを残す
        try await record(.writeFile, target: id, detail: "\(path) (\(contents.count) bytes)") {
            try await base.writeFile(id: id, path: path, contents: contents)
        }
    }

    /// エージェントがサンドボックスから何を持ち出したかを追えるよう、読み出しも中身なしで記録する。
    public func readFile(id: String, path: String, maxBytes: Int) async throws -> Data {
        do {
            let data = try await base.readFile(id: id, path: path, maxBytes: maxBytes)
            await log.append(ActivityEvent(actor: actor, action: .readFile, target: id, detail: "\(path) (\(data.count) bytes)"))
            return data
        } catch {
            await log.append(ActivityEvent(actor: actor, action: .readFile, target: id, detail: path, isSuccess: false, errorMessage: "\(error)"))
            throw error
        }
    }

    public func stats(id: String) async throws -> ContainerMetrics {
        try await base.stats(id: id)
    }

    public func startWaitingForExit(id: String) async throws -> ExitCodeWaiter {
        var waiter: ExitCodeWaiter?
        try await record(.start, target: id) { waiter = try await base.startWaitingForExit(id: id) }
        return waiter!
    }

    public func waitForExit(id: String) async throws -> Int32 {
        try await base.waitForExit(id: id)
    }

    private func record(
        _ action: ActivityAction,
        target: String,
        detail: String? = nil,
        operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
            await log.append(ActivityEvent(actor: actor, action: action, target: target, detail: detail))
        } catch {
            await log.append(ActivityEvent(actor: actor, action: action, target: target, detail: detail, isSuccess: false, errorMessage: "\(error)"))
            throw error
        }
    }
}
