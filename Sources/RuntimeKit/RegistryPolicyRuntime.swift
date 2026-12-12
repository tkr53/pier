import Foundation

/// イメージ参照から実際に取得するレジストリを求める。取得を行う実装と同じ解釈をしないと許可リストをすり抜けられるため、
/// 解決はランタイム側（XPC実装なら apple/container 自身のパーサーと既定レジストリ設定）に任せる。
public protocol RegistryResolver: Sendable {
    func registry(of image: String) async throws -> String
}

/// イメージの取得はホストが行うため、サンドボックスのネットワークを切っていても、イメージ名に情報を載せて外部へ送れてしまう。
/// コンテナを作るすべての経路（compose・サンドボックス）をここに通し、取得先を許可リストのレジストリに限定する。
public struct RegistryPolicyRuntime: ContainerRuntime {
    private let base: any ContainerRuntime
    private let allowedRegistries: Set<String>
    private let resolver: any RegistryResolver

    public init(base: any ContainerRuntime, allowedRegistries: Set<String>, resolver: any RegistryResolver) {
        self.base = base
        self.allowedRegistries = allowedRegistries
        self.resolver = resolver
    }

    public func list() async throws -> [ContainerSummary] { try await base.list() }
    public func create(_ spec: ContainerSpec) async throws {
        let registry = try await resolver.registry(of: spec.image)
        guard allowedRegistries.contains(registry) else { throw ContainerRuntimeError.registryNotAllowed(registry) }
        try await base.create(spec)
    }
    public func start(id: String) async throws { try await base.start(id: id) }
    public func stop(id: String) async throws { try await base.stop(id: id) }
    public func delete(id: String) async throws { try await base.delete(id: id) }
    public func logs(id: String, tailLines: Int) async throws -> [String] { try await base.logs(id: id, tailLines: tailLines) }
    public func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
        try await base.exec(id: id, command: command, timeout: timeout)
    }
    public func writeFile(id: String, path: String, contents: Data) async throws {
        try await base.writeFile(id: id, path: path, contents: contents)
    }
    public func readFile(id: String, path: String, maxBytes: Int) async throws -> Data {
        try await base.readFile(id: id, path: path, maxBytes: maxBytes)
    }
    public func stats(id: String) async throws -> ContainerMetrics { try await base.stats(id: id) }
    public func startWaitingForExit(id: String) async throws -> ExitCodeWaiter { try await base.startWaitingForExit(id: id) }
    public func waitForExit(id: String) async throws -> Int32 { try await base.waitForExit(id: id) }
}
