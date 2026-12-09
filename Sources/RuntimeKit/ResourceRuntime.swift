import Foundation

/// コンテナ以外の資源（名前付きボリュームとネットワーク）の操作。コンテナの操作とは使う入口が違うため、別のプロトコルに分ける。
public protocol ResourceRuntime: Sendable {
    func listVolumes() async throws -> [VolumeSummary]
    func createVolume(name: String, labels: [String: String]) async throws
    func deleteVolume(name: String) async throws
    func listNetworks() async throws -> [NetworkSummary]
    /// subnet は IPv4 の CIDR。nil ならデーモンが空いている範囲を選ぶ。isInternal なら外に出られない（host-only）。
    func createNetwork(name: String, subnet: String?, isInternal: Bool, labels: [String: String]) async throws
    func deleteNetwork(name: String) async throws
}

public struct VolumeSummary: Sendable, Equatable, Identifiable {
    public var name: String
    public var driver: String
    public var createdAt: Date
    public var labels: [String: String]
    /// ボリュームに割り当てた容量（疎なディスクイメージの上限）。実際の使用量ではない。
    public var capacityBytes: UInt64?
    /// ディスクイメージが実際にホストのディスクを使っている量。
    public var usedBytes: UInt64?

    public var id: String { name }

    public init(name: String, driver: String = "local", createdAt: Date, labels: [String: String] = [:], capacityBytes: UInt64? = nil, usedBytes: UInt64? = nil) {
        self.name = name
        self.driver = driver
        self.createdAt = createdAt
        self.labels = labels
        self.capacityBytes = capacityBytes
        self.usedBytes = usedBytes
    }
}

public struct NetworkSummary: Sendable, Equatable, Identifiable {
    public static let defaultName = "default"

    public var name: String
    public var ipv4Subnet: String?
    public var ipv4Gateway: String?
    /// apple/container が用意した既定のネットワーク。消すとコンテナがつながる先がなくなる。
    public var isBuiltin: Bool
    /// 外に出られない（host-only）ネットワーク。
    public var isInternal: Bool
    public var createdAt: Date
    public var labels: [String: String]

    public var id: String { name }

    public init(name: String, ipv4Subnet: String? = nil, ipv4Gateway: String? = nil, isBuiltin: Bool = false, isInternal: Bool = false, createdAt: Date, labels: [String: String] = [:]) {
        self.name = name
        self.ipv4Subnet = ipv4Subnet
        self.ipv4Gateway = ipv4Gateway
        self.isBuiltin = isBuiltin
        self.isInternal = isInternal
        self.createdAt = createdAt
        self.labels = labels
    }
}

public enum ResourceRuntimeError: Error, Equatable {
    case alreadyExists(name: String)
    case notFound(name: String)
}
