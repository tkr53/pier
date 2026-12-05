import Foundation

/// apple/containerの型を上位層に漏らさないための境界。GUI・compose CLI・MCPはすべてこのプロトコル越しにランタイムを操作する。
public protocol ContainerRuntime: Sendable {
    func list() async throws -> [ContainerSummary]
    func create(_ spec: ContainerSpec) async throws
    func start(id: String) async throws
    func stop(id: String) async throws
    func delete(id: String) async throws
    /// 末尾から最大 tailLines 行を古い順で返す。
    func logs(id: String, tailLines: Int) async throws -> [String]
    /// 実行中のコンテナ内でコマンドを実行し、終了まで待つ。timeoutを過ぎたら強制終了する。
    func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult
    func writeFile(id: String, path: String, contents: Data) async throws
    /// maxBytesを超える部分は読まない。
    func readFile(id: String, path: String, maxBytes: Int) async throws -> Data
}

public struct ContainerSpec: Sendable, Equatable {
    public var id: String
    public var image: String
    public var ports: [String]
    public var environment: [String: String]
    public var labels: [String: String]
    /// nilならイメージの既定エントリポイントを使う。
    public var entrypoint: String?
    public var arguments: [String]
    public var isNetworkEnabled: Bool

    public init(
        id: String,
        image: String,
        ports: [String] = [],
        environment: [String: String] = [:],
        labels: [String: String] = [:],
        entrypoint: String? = nil,
        arguments: [String] = [],
        isNetworkEnabled: Bool = true
    ) {
        self.id = id
        self.image = image
        self.ports = ports
        self.environment = environment
        self.labels = labels
        self.entrypoint = entrypoint
        self.arguments = arguments
        self.isNetworkEnabled = isNetworkEnabled
    }
}

public struct ExecResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var isTimedOut: Bool
    /// stdout/stderrのどちらかが上限で打ち切られた。
    public var isTruncated: Bool

    public init(exitCode: Int32, stdout: String = "", stderr: String = "", isTimedOut: Bool = false, isTruncated: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.isTimedOut = isTimedOut
        self.isTruncated = isTruncated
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
    case notRunning(id: String)
    case fileNotFound(id: String, path: String)
}
