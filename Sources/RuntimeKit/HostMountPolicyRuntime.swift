import Foundation

/// エージェントがホストのファイル（鍵や設定）をコンテナ経由で読めないよう、ホストのパスのマウントを拒否する。
public struct HostMountPolicyRuntime: ContainerRuntime {
    private let base: any ContainerRuntime

    public init(base: any ContainerRuntime) {
        self.base = base
    }

    public func list() async throws -> [ContainerSummary] { try await base.list() }
    public func create(_ spec: ContainerSpec) async throws {
        for volume in spec.volumes {
            if case .hostPath(let path) = volume.source { throw ContainerRuntimeError.hostMountNotAllowed(path) }
            try volume.validate()
        }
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
