/// 実VMを起動せずにCore層・MCP層をテストするための実装。
public actor InMemoryContainerRuntime: ContainerRuntime {
    private var containers: [String: ContainerSummary] = [:]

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

    private func updateStatus(id: String, to status: ContainerStatus) throws {
        guard containers[id] != nil else { throw ContainerRuntimeError.notFound(id: id) }
        containers[id]?.status = status
    }
}
