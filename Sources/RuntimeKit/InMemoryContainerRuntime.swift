import Foundation

/// 実VMを起動せずにCore層・MCP層をテストするための実装。
public actor InMemoryContainerRuntime: ContainerRuntime {
    private var containers: [String: ContainerSummary] = [:]
    private var nextAddressSuffix = 1
    private var logLines: [String: [String]] = [:]
    private var specs: [String: ContainerSpec] = [:]
    private var files: [String: [String: Data]] = [:]
    private var metrics: [String: ContainerMetrics] = [:]
    private var exitCodes: [String: Int32] = [:]
    private var execHandler: @Sendable (String, [String]) -> ExecResult = { _, _ in ExecResult(exitCode: 0) }
    public private(set) var lastExecTimeout: Duration?

    public init() {}

    public func spec(for id: String) -> ContainerSpec? {
        specs[id]
    }

    public func setExecHandler(_ handler: @escaping @Sendable (_ id: String, _ command: [String]) -> ExecResult) {
        execHandler = handler
    }

    public func list() -> [ContainerSummary] {
        containers.values.sorted { $0.id < $1.id }
    }

    public func create(_ spec: ContainerSpec) throws {
        guard containers[spec.id] == nil else { throw ContainerRuntimeError.alreadyExists(id: spec.id) }
        var summary = ContainerSummary(id: spec.id, image: spec.image, status: .stopped, labels: spec.labels)
        summary.volumeNames = spec.volumes.compactMap { mount in
            guard case .named(let name) = mount.source else { return nil }
            return name
        }
        let networks = spec.networkNames.isEmpty ? [NetworkSummary.defaultName] : spec.networkNames
        summary.networkNames = spec.isNetworkEnabled ? networks : []
        containers[spec.id] = summary
        specs[spec.id] = spec
    }

    public func start(id: String) throws {
        try updateStatus(id: id, to: .running)
    }

    public func stop(id: String) throws {
        try updateStatus(id: id, to: .stopped)
    }

    public func delete(id: String) throws {
        guard containers.removeValue(forKey: id) != nil else { throw ContainerRuntimeError.notFound(id: id) }
        specs[id] = nil
        files[id] = nil
    }

    public func exec(id: String, command: [String], timeout: Duration) throws -> ExecResult {
        try requireRunning(id)
        lastExecTimeout = timeout
        return execHandler(id, command)
    }

    public func writeFile(id: String, path: String, contents: Data) throws {
        try requireRunning(id)
        files[id, default: [:]][path] = contents
    }

    public func readFile(id: String, path: String, maxBytes: Int) throws -> Data {
        try requireRunning(id)
        guard let data = files[id]?[path] else { throw ContainerRuntimeError.fileNotFound(id: id, path: path) }
        return data.prefix(maxBytes)
    }

    public func stats(id: String) throws -> ContainerMetrics {
        try requireRunning(id)
        return metrics[id] ?? ContainerMetrics()
    }

    /// 決めていないコンテナは、終わらないジョブと同じく待ち続ける。
    public func setExitCode(_ code: Int32, for id: String) {
        exitCodes[id] = code
    }

    public func startWaitingForExit(id: String) throws -> ExitCodeWaiter {
        try start(id: id)
        return { try await self.waitForExit(id: id) }
    }

    public func waitForExit(id: String) async throws -> Int32 {
        try requireRunning(id)
        while exitCodes[id] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try updateStatus(id: id, to: .stopped)
        // apple/container と同じく、終了コードは 1 回の実行につき 1 回だけ返す
        return exitCodes.removeValue(forKey: id)!
    }

    public func setMetrics(_ value: ContainerMetrics, for id: String) {
        metrics[id] = value
    }

    private func requireRunning(_ id: String) throws {
        guard let container = containers[id] else { throw ContainerRuntimeError.notFound(id: id) }
        guard container.status == .running else { throw ContainerRuntimeError.notRunning(id: id) }
    }

    public func logs(id: String, tailLines: Int) throws -> [String] {
        guard containers[id] != nil else { throw ContainerRuntimeError.notFound(id: id) }
        return Array((logLines[id] ?? []).suffix(tailLines))
    }

    public func appendLog(id: String, line: String) {
        logLines[id, default: []].append(line)
    }

    private func updateStatus(id: String, to status: ContainerStatus) throws {
        guard containers[id] != nil else { throw ContainerRuntimeError.notFound(id: id) }
        containers[id]?.status = status
        // 本物と同じく、起動のたびに別のアドレスになりうることを再現する
        if status == .running {
            nextAddressSuffix += 1
            let networks = containers[id]?.networkNames ?? []
            let addresses = networks.enumerated().map { index, network in (network, "10.\(88 + index).0.\(nextAddressSuffix)") }
            containers[id]?.ipv4AddressesByNetwork = Dictionary(uniqueKeysWithValues: addresses)
            containers[id]?.ipv4Address = addresses.first?.1 ?? "10.88.0.\(nextAddressSuffix)"
        } else {
            containers[id]?.ipv4Address = nil
            containers[id]?.ipv4AddressesByNetwork = [:]
        }
    }
}
