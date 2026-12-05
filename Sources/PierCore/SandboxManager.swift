import Foundation
import RuntimeKit

public enum SandboxLabel {
    public static let sandbox = "pier.sandbox"
    public static let networkEnabled = "pier.sandbox.network"
}

public enum SandboxError: Error, Equatable {
    case notASandbox(id: String)
    case emptyCommand
    case relativePath(String)
    case fileTooLarge(limit: Int)
    case registryNotAllowed(String)
}

public struct SandboxInfo: Sendable, Equatable {
    public var id: String
    public var image: String
    public var status: ContainerStatus
    public var isNetworkEnabled: Bool

    init(_ summary: ContainerSummary) {
        id = summary.id
        image = summary.image
        status = summary.status
        isNetworkEnabled = summary.labels[SandboxLabel.networkEnabled] == "true"
    }
}

/// エージェントがコードを試すための使い捨てVM。操作はpier.sandboxラベル付きのコンテナに限定し、
/// composeで動かしている業務用コンテナなどにエージェントが手を出せないようにする。
public struct SandboxManager: Sendable {
    public static let defaultImage = "docker.io/library/alpine:latest"
    public static let defaultExecTimeout: Duration = .seconds(60)
    public static let maxExecTimeout: Duration = .seconds(600)
    public static let maxFileBytes = 1 << 20
    private static let minExecTimeout: Duration = .seconds(1)
    private static let idSuffixLength = 8
    /// イメージ既定のコマンドはすぐ終了することがあるため、何もしないプロセスで VM を起動したままにする
    private static let keepAliveEntrypoint = "tail"
    private static let keepAliveArguments = ["-f", "/dev/null"]

    public static let defaultAllowedRegistries: Set<String> = ["docker.io"]
    private static let implicitRegistry = "docker.io"

    private let runtime: any ContainerRuntime
    private let allowedRegistries: Set<String>

    /// イメージの取得はホストが行うため、サンドボックスのネットワークを切っていてもイメージ名で外部に情報を送れてしまう。
    /// 取得先を許可リストのレジストリに限定してその経路を塞ぐ。
    public init(runtime: any ContainerRuntime, allowedRegistries: Set<String> = defaultAllowedRegistries) {
        self.runtime = runtime
        self.allowedRegistries = allowedRegistries
    }

    /// `python:3` のようにレジストリを省略した参照は docker.io とみなす（OCIの慣例）。
    static func registry(of image: String) -> String {
        guard let firstComponent = image.split(separator: "/", maxSplits: 1).first,
              image.contains("/") else { return implicitRegistry }
        let looksLikeHost = firstComponent.contains(".") || firstComponent.contains(":") || firstComponent == "localhost"
        return looksLikeHost ? String(firstComponent) : implicitRegistry
    }

    public func create(image: String = defaultImage, isNetworkEnabled: Bool = false) async throws -> SandboxInfo {
        let registry = Self.registry(of: image)
        guard allowedRegistries.contains(registry) else { throw SandboxError.registryNotAllowed(registry) }
        let id = "sandbox-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(Self.idSuffixLength)
        let spec = ContainerSpec(
            id: id,
            image: image,
            labels: [SandboxLabel.sandbox: "true", SandboxLabel.networkEnabled: String(isNetworkEnabled)],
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
