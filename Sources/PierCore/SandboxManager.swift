import Foundation
import RuntimeKit

public enum SandboxLabel {
    public static let sandbox = "pier.sandbox"
    public static let networkEnabled = "pier.sandbox.network"
    /// ISO 8601。エージェントが破棄を忘れても、GUI や MCP サーバーがこの時刻を過ぎたものを消す。
    public static let expiresAt = "pier.sandbox.expires_at"
}

public enum SandboxError: Error, Equatable {
    case notASandbox(id: String)
    case emptyCommand
    case relativePath(String)
    case fileTooLarge(limit: Int)
}

public struct SandboxInfo: Sendable, Equatable {
    public var id: String
    public var image: String
    public var status: ContainerStatus
    public var isNetworkEnabled: Bool
    /// 期限のラベルがない（期限導入前に作られた）サンドボックスでは nil。
    public var expiresAt: Date?

    public init(_ summary: ContainerSummary) {
        id = summary.id
        image = summary.image
        status = summary.status
        isNetworkEnabled = summary.labels[SandboxLabel.networkEnabled] == "true"
        expiresAt = summary.labels[SandboxLabel.expiresAt].flatMap { try? Date($0, strategy: .iso8601) }
    }
}

/// エージェントがコードを試すための使い捨てVM。操作はpier.sandboxラベル付きのコンテナに限定し、
/// composeで動かしている業務用コンテナなどにエージェントが手を出せないようにする。
public struct SandboxManager: Sendable {
    public static let defaultImage = "docker.io/library/alpine:latest"
    public static let defaultExecTimeout: Duration = .seconds(60)
    public static let maxExecTimeout: Duration = .seconds(600)
    public static let maxFileBytes = 1 << 20
    public static let defaultTTL: Duration = .seconds(60 * 60)
    public static let maxTTL: Duration = .seconds(24 * 60 * 60)
    private static let minTTL: Duration = .seconds(60)
    private static let minExecTimeout: Duration = .seconds(1)
    private static let idSuffixLength = 8
    /// イメージ既定のコマンドはすぐ終了することがあるため、何もしないプロセスで VM を起動したままにする
    // PID 1 はハンドラのないシグナルを無視するため、tail だと停止時に猶予時間ぶん SIGKILL を待つことになる。
    // trap で SIGTERM を受け、wait 中に届けばすぐ終了する（前面の sleep だと終わるまでトラップが走らない）
    private static let keepAliveEntrypoint = "/bin/sh"
    private static let keepAliveArguments = ["-c", "trap 'exit 0' TERM INT; while :; do sleep 3600 & wait $!; done"]

    private let runtime: any ContainerRuntime
    private let now: @Sendable () -> Date

    public init(runtime: any ContainerRuntime, now: @escaping @Sendable () -> Date = Date.init) {
        self.runtime = runtime
        self.now = now
    }

    public func create(image: String = defaultImage, isNetworkEnabled: Bool = false, ttl: Duration = defaultTTL) async throws -> SandboxInfo {
        let clampedTTL = min(max(ttl, Self.minTTL), Self.maxTTL)
        let expiresAt = now() + TimeInterval(clampedTTL.components.seconds)
        let id = "sandbox-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(Self.idSuffixLength)
        let spec = ContainerSpec(
            id: id,
            image: image,
            labels: [
                SandboxLabel.sandbox: "true",
                SandboxLabel.networkEnabled: String(isNetworkEnabled),
                SandboxLabel.expiresAt: expiresAt.formatted(.iso8601),
            ],
            entrypoint: Self.keepAliveEntrypoint,
            arguments: Self.keepAliveArguments,
            isNetworkEnabled: isNetworkEnabled
        )
        try await runtime.create(spec)
        do {
            try await runtime.start(id: id)
        } catch {
            // 起動できなかった抜け殻を残すとエージェントが後片付けできないため、ここで消す
            try? await runtime.delete(id: id)
            throw error
        }
        return SandboxInfo(ContainerSummary(id: id, image: image, status: .running, labels: spec.labels))
    }

    /// 期限を過ぎたサンドボックスを消し、消した ID を返す。1つ消せなくても残りは続け、最後に最初の失敗を投げる。
    @discardableResult
    public func reapExpired() async throws -> [String] {
        let currentTime = now()
        let expired = try await list().filter { sandbox in
            guard let expiresAt = sandbox.expiresAt else { return false }
            return expiresAt <= currentTime
        }
        var reaped: [String] = []
        var firstError: (any Error)?
        // 1つの失敗で残りの期限切れまで放置しないよう、全件試してからまとめて知らせる
        for sandbox in expired {
            do {
                try await destroy(id: sandbox.id)
                reaped.append(sandbox.id)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        return reaped
    }

    public func list() async throws -> [SandboxInfo] {
        try await runtime.list()
            .filter { $0.labels[SandboxLabel.sandbox] == "true" }
            .map(SandboxInfo.init)
    }

    public func exec(id: String, command: [String], timeout: Duration = defaultExecTimeout) async throws -> ExecResult {
        guard !command.isEmpty else { throw SandboxError.emptyCommand }
        try await requireSandbox(id)
        let clampedTimeout = min(max(timeout, Self.minExecTimeout), Self.maxExecTimeout)
        return try await runtime.exec(id: id, command: command, timeout: clampedTimeout)
    }

    public func writeFile(id: String, path: String, contents: Data) async throws {
        try await requireSandbox(id)
        try Self.requireAbsolute(path)
        guard contents.count <= Self.maxFileBytes else { throw SandboxError.fileTooLarge(limit: Self.maxFileBytes) }
        try await runtime.writeFile(id: id, path: path, contents: contents)
    }

    public func readFile(id: String, path: String) async throws -> Data {
        try await requireSandbox(id)
        try Self.requireAbsolute(path)
        return try await runtime.readFile(id: id, path: path, maxBytes: Self.maxFileBytes)
    }

    public func destroy(id: String) async throws {
        let sandbox = try await requireSandbox(id)
        if sandbox.status == .running {
            try await runtime.stop(id: id)
        }
        try await runtime.delete(id: id)
    }

    @discardableResult
    private func requireSandbox(_ id: String) async throws -> ContainerSummary {
        guard let container = try await runtime.list().first(where: { $0.id == id }) else {
            throw ContainerRuntimeError.notFound(id: id)
        }
        guard container.labels[SandboxLabel.sandbox] == "true" else {
            throw SandboxError.notASandbox(id: id)
        }
        return container
    }

    private static func requireAbsolute(_ path: String) throws {
        guard path.hasPrefix("/") else { throw SandboxError.relativePath(path) }
    }
}
