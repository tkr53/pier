import Foundation

/// MCP サーバーはエージェントが起動する別プロセスなので、GUI とはファイルで承認をやり取りする。
/// 同じユーザーで動くプロセスなら応答を偽造できる。守れるのは MCP 経由の操作だけで、シェルを持つエージェントは対象外。
public struct FileApprovalChannel: Sendable {
    /// GUI はこれより短い間隔で生存確認を更新する。古ければ GUI は起動していないとみなす。
    public static let heartbeatLifetime: TimeInterval = 10
    /// 応答を待つ MCP サーバーが途中で終了すると要求ファイルが残る。待ち時間を過ぎたものは GUI に出さずに消す。
    public static let requestLifetime: Duration = FileApprovalProvider.defaultTimeout + .seconds(30)
    private static let requestSuffix = ".request.json"
    private static let responseSuffix = ".response.json"
    private static let heartbeatFileName = "approver.heartbeat"
    private static let directoryPermissions = 0o700
    private static let filePermissions = 0o600

    public static var defaultDirectory: URL {
        FileActivityLog.defaultURL.deletingLastPathComponent().appendingPathComponent("approvals", isDirectory: true)
    }

    private let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL = defaultDirectory, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    // MARK: GUI 側

    public func markApproverAlive() throws {
        try write(Data(now().formatted(.iso8601).utf8), to: directory.appendingPathComponent(Self.heartbeatFileName))
    }

    public func pendingRequests() throws -> [ApprovalRequest] {
        let oldestAllowed = now() - TimeInterval(Self.requestLifetime.components.seconds)
        return try fileNames()
            .filter { $0.hasSuffix(Self.requestSuffix) }
            .compactMap { name -> ApprovalRequest? in
                let id = String(name.dropLast(Self.requestSuffix.count))
                guard !FileManager.default.fileExists(atPath: responseURL(id).path) else { return nil }
                return try? Self.decoder.decode(ApprovalRequest.self, from: Data(contentsOf: directory.appendingPathComponent(name)))
            }
            .filter { request in
                guard request.requestedAt >= oldestAllowed else {
                    withdraw(request.id)
                    return false
                }
                return true
            }
            .sorted { $0.requestedAt < $1.requestedAt }
    }

    public func respond(to id: UUID, isApproved: Bool) throws {
        try write(Self.encoder.encode(Response(isApproved: isApproved)), to: responseURL(id.uuidString))
    }

    // MARK: MCP 側

    public var isApproverAlive: Bool {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(Self.heartbeatFileName)),
              let beat = try? Date(String(decoding: data, as: UTF8.self), strategy: .iso8601) else { return false }
        return now().timeIntervalSince(beat) <= Self.heartbeatLifetime
    }

    public func submit(_ request: ApprovalRequest) throws {
        try write(Self.encoder.encode(request), to: directory.appendingPathComponent(request.id.uuidString + Self.requestSuffix))
    }

    public func response(for id: UUID) throws -> Bool? {
        let url = responseURL(id.uuidString)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(Response.self, from: Data(contentsOf: url)).isApproved
    }

    public func withdraw(_ id: UUID) {
        for url in [directory.appendingPathComponent(id.uuidString + Self.requestSuffix), responseURL(id.uuidString)] {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                continue
            } catch {
                FileHandle.standardError.write(Data("pier: failed to remove \(url.lastPathComponent): \(error)\n".utf8))
            }
        }
    }

    // MARK: 共通

    private struct Response: Codable {
        var isApproved: Bool
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func responseURL(_ id: String) -> URL {
        directory.appendingPathComponent(id + Self.responseSuffix)
    }

    private func fileNames() throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// 相手が書きかけのファイルを読まないよう、一時ファイルに書いてから置き換える。
    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: Self.directoryPermissions])
        // 既にあったディレクトリには作成時の権限が効かないため、要求の中身を他のユーザーに見せないよう毎回揃える
        try FileManager.default.setAttributes([.posixPermissions: Self.directoryPermissions], ofItemAtPath: directory.path)
        let temporaryURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: data, attributes: [.posixPermissions: Self.filePermissions]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporaryURL.path])
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporaryURL)
    }
}

public struct FileApprovalProvider: ApprovalProvider {
    public static let defaultTimeout: Duration = .seconds(120)
    private static let pollInterval: Duration = .milliseconds(500)

    private let channel: FileApprovalChannel
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        channel: FileApprovalChannel = FileApprovalChannel(),
        timeout: Duration = defaultTimeout,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.channel = channel
        self.timeout = timeout
        self.sleep = sleep
    }

    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        guard channel.isApproverAlive else { return .unavailable }
        do {
            try channel.submit(request)
        } catch {
            FileHandle.standardError.write(Data("pier: failed to submit approval request: \(error)\n".utf8))
            return .unavailable
        }
        defer { channel.withdraw(request.id) }

        var waited = Duration.zero
        while waited < timeout {
            do {
                if let isApproved = try channel.response(for: request.id) {
                    return isApproved ? .approved : .denied(reason: "The user denied this in the Pier app.")
                }
                try await sleep(Self.pollInterval)
            } catch is CancellationError {
                return .denied(reason: "The approval request was cancelled.")
            } catch {
                return .denied(reason: "Could not read the approval response: \(error)")
            }
            waited += Self.pollInterval
        }
        return .denied(reason: "The approval request timed out after \(timeout.components.seconds) seconds.")
    }
}
