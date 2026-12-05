/// 実VMを起動せずにCore層・MCP層をテストするための実装。
public actor InMemoryContainerRuntime: ContainerRuntime {
    private var containers: [String: ContainerSummary] = [:]
    private var logLines: [String: [String]] = [:]

    public init() {}

    public func list() -> [ContainerSummary] {
        containers.values.sorted { $0.id < $1.id }
    }

    public func create(_ spec: ContainerSpec) throws {
        guard containers[spec.id] == nil else { throw ContainerRuntimeError.alreadyExists(id: spec.id) }
        containers[spec.id] = ContainerSummary(id: spec.id, image: spec.image, status: .stopped, labels: spec.labels)
    }

    public func start(id: String) throws {
        try updateStatus(id: id, to: .running)
    }

    public func stop(id: String) throws {
        try updateStatus(id: id, to: .stopped)
    }

    public func delete(id: String) throws {
        guard containers.removeValue(forKey: id) != nil else { throw ContainerRuntimeError.notFound(id: id) }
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
    }
}
