/// apple/containerの型を上位層に漏らさないための境界。GUI・compose CLI・MCPはすべてこのプロトコル越しにランタイムを操作する。
public protocol ContainerRuntime: Sendable {
    func list() async throws -> [ContainerSummary]
    func create(_ spec: ContainerSpec) async throws
    func start(id: String) async throws
    func stop(id: String) async throws
    func delete(id: String) async throws
    /// 末尾から最大 tailLines 行を古い順で返す。
    func logs(id: String, tailLines: Int) async throws -> [String]
}

public struct ContainerSpec: Sendable, Equatable {
    public var id: String
    public var image: String
    public var ports: [String]
    public var environment: [String: String]
    public var labels: [String: String]

    public init(
        id: String,
        image: String,
        ports: [String] = [],
        environment: [String: String] = [:],
        labels: [String: String] = [:]
    ) {
        self.id = id
        self.image = image
        self.ports = ports
        self.environment = environment
        self.labels = labels
    }
}

public struct ContainerSummary: Sendable, Equatable {
    public var id: String
    public var image: String
    public var status: ContainerStatus
    public var labels: [String: String]

    public init(id: String, image: String, status: ContainerStatus, labels: [String: String] = [:]) {
        self.id = id
        self.image = image
        self.status = status
        self.labels = labels
    }
}

public enum ContainerStatus: String, Sendable, Equatable {
    case running, stopped, stopping, unknown
}

public enum ContainerRuntimeError: Error, Equatable {
    case alreadyExists(id: String)
    case notFound(id: String)
}
