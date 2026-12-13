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
    /// 実行中のコンテナの累積メトリクス。CPU使用率は2回の計測の差分から求める。
    func stats(id: String) async throws -> ContainerMetrics
    /// 起動し、init プロセスの終了コードを待つ関数を返す。apple/container は終わったコンテナの終了コードを残さないため、
    /// 起動より前に待ちを登録して、すぐ終わるプロセスでも取りこぼさないようにする。返す関数はキャンセルに応じること。
    func startWaitingForExit(id: String) async throws -> ExitCodeWaiter
    /// 動いているコンテナの init プロセスの終了コードを待つ。キャンセルに応じること。
    func waitForExit(id: String) async throws -> Int32
}

public typealias ExitCodeWaiter = @Sendable () async throws -> Int32

/// 終了コードを扱わない（テスト用などの）ランタイムは、使われたときに分かるよう失敗する。
extension ContainerRuntime {
    public func startWaitingForExit(id: String) async throws -> ExitCodeWaiter {
        throw ContainerRuntimeError.exitCodeUnavailable(id: id)
    }

    public func waitForExit(id: String) async throws -> Int32 {
        throw ContainerRuntimeError.exitCodeUnavailable(id: id)
    }
}

public struct ContainerMetrics: Sendable, Equatable {
    public var cpuUsageMicroseconds: UInt64?
    public var memoryUsageBytes: UInt64?
    public var memoryLimitBytes: UInt64?
    public var networkReceivedBytes: UInt64?
    public var networkSentBytes: UInt64?
    public var processCount: UInt64?

    public init(
        cpuUsageMicroseconds: UInt64? = nil,
        memoryUsageBytes: UInt64? = nil,
        memoryLimitBytes: UInt64? = nil,
        networkReceivedBytes: UInt64? = nil,
        networkSentBytes: UInt64? = nil,
        processCount: UInt64? = nil
    ) {
        self.cpuUsageMicroseconds = cpuUsageMicroseconds
        self.memoryUsageBytes = memoryUsageBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.networkReceivedBytes = networkReceivedBytes
        self.networkSentBytes = networkSentBytes
        self.processCount = processCount
    }
}

public struct VolumeMount: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// 絶対パスであること。
        case hostPath(String)
        case named(String)
        case anonymous
    }

    public var source: Source
    public var target: String
    public var isReadOnly: Bool

    public init(source: Source, target: String, isReadOnly: Bool = false) {
        self.source = source
        self.target = target
        self.isReadOnly = isReadOnly
    }
}

extension VolumeMount {
    /// `--volume SOURCE:TARGET[:MODE]` に組み立てるため、区切り文字が混ざると別の種類のマウント（ホストのパス）に化ける。
    public func validate() throws {
        let isTargetSafe = target.hasPrefix("/") && !target.contains(where: { $0 == ":" || $0 == "," || $0.isWhitespace || $0.isControlCharacter })
        guard isTargetSafe else { throw ContainerRuntimeError.invalidVolume(target) }
        switch source {
        case .hostPath(let path):
            guard path.hasPrefix("/"), !path.contains(where: { $0 == ":" || $0.isControlCharacter }) else {
                throw ContainerRuntimeError.invalidVolume(path)
            }
        case .named(let name):
            guard Self.isValidVolumeName(name) else { throw ContainerRuntimeError.invalidVolume(name) }
        case .anonymous:
            break
        }
    }

    public static func isValidVolumeName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9_.-]*/#) != nil
    }
}

private extension Character {
    var isControlCharacter: Bool { unicodeScalars.contains { $0.properties.generalCategory == .control } }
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
    public var volumes: [VolumeMount]
    /// つなぐネットワーク。空なら組み込みの default につなぐ。
    public var networkNames: [String] = []
    /// 最初のネットワーク上の DNS 名（完全修飾）。apple/container のコンテナ用 DNS が解決する。
    public var networkAliases: [String] = []
    /// resolv.conf の search。短いサービス名を networkAliases で引けるようにする。
    public var dnsSearchDomains: [String] = []
    /// nil ならイメージの USER で動かす。
    public var user: String?

    public init(
        id: String,
        image: String,
        ports: [String] = [],
        environment: [String: String] = [:],
        labels: [String: String] = [:],
        entrypoint: String? = nil,
        arguments: [String] = [],
        isNetworkEnabled: Bool = true,
        volumes: [VolumeMount] = []
    ) {
        self.id = id
        self.image = image
        self.ports = ports
        self.environment = environment
        self.labels = labels
        self.entrypoint = entrypoint
        self.arguments = arguments
        self.isNetworkEnabled = isNetworkEnabled
        self.volumes = volumes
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

public struct ContainerSummary: Sendable, Equatable, Identifiable {
    public var id: String
    public var image: String
    public var status: ContainerStatus
    public var labels: [String: String]
    /// 実行中のときだけ割り当てられる。最初のネットワークのアドレス。
    public var ipv4Address: String?
    /// 実行中のときだけ割り当てられる。別のネットワークのアドレスには届かないので、相手と共通のネットワークのものを使う。
    public var ipv4AddressesByNetwork: [String: String] = [:]
    /// マウントしている名前付きボリューム。使用中のボリュームを消さないために使う。
    public var volumeNames: [String] = []
    /// 接続しているネットワーク。ネットワークを切ったサンドボックスでは空。
    public var networkNames: [String] = []

    public init(id: String, image: String, status: ContainerStatus, labels: [String: String] = [:], ipv4Address: String? = nil) {
        self.id = id
        self.image = image
        self.status = status
        self.labels = labels
        self.ipv4Address = ipv4Address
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
    case registryNotAllowed(String)
    case hostMountNotAllowed(String)
    case invalidVolume(String)
    case exitCodeUnavailable(id: String)
}
