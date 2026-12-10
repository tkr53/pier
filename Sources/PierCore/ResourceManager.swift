import Foundation
import PierLocalization
import RuntimeKit

public struct VolumeInfo: Sendable, Equatable, Identifiable {
    public var summary: VolumeSummary
    /// このボリュームをマウントしているコンテナの ID（停止中も含む）。
    public var usedBy: [String]

    public var id: String { summary.name }
    public var name: String { summary.name }
}

public struct NetworkInfo: Sendable, Equatable, Identifiable {
    public var summary: NetworkSummary
    /// このネットワークに接続しているコンテナの ID（停止中も含む）。
    public var usedBy: [String]

    public var id: String { summary.name }
    public var name: String { summary.name }
}

public enum ResourceError: Error, Equatable, CustomStringConvertible {
    case inUse(name: String, containers: [String])
    case builtinNetwork(name: String)

    public var description: String {
        switch self {
        case .inUse(let name, let containers):
            String(localized: "\(name) is used by \(containers.joined(separator: ", ")). Delete those containers first.", bundle: .pierLocalized)
        case .builtinNetwork(let name):
            String(localized: "\(name) is the built-in network and cannot be deleted.", bundle: .pierLocalized)
        }
    }
}

/// ボリュームとネットワークを、どのコンテナが使っているかと合わせて扱う。
public struct ResourceManager: Sendable {
    private let resources: any ResourceRuntime
    private let containers: any ContainerRuntime

    public init(resources: any ResourceRuntime, containers: any ContainerRuntime) {
        self.resources = resources
        self.containers = containers
    }

    public func volumes() async throws -> [VolumeInfo] {
        Self.volumes(try await resources.listVolumes(), usedBy: try await containers.list())
    }

    public func networks() async throws -> [NetworkInfo] {
        Self.networks(try await resources.listNetworks(), usedBy: try await containers.list())
    }

    /// 一覧を取り直さずに使用状況を添えられるよう、取得済みのコンテナ一覧から組み立てる。
    public static func volumes(_ volumes: [VolumeSummary], usedBy containers: [ContainerSummary]) -> [VolumeInfo] {
        volumes.map { volume in
            VolumeInfo(summary: volume, usedBy: containers.filter { $0.volumeNames.contains(volume.name) }.map(\.id).sorted())
        }
    }

    public static func networks(_ networks: [NetworkSummary], usedBy containers: [ContainerSummary]) -> [NetworkInfo] {
        networks.map { network in
            NetworkInfo(summary: network, usedBy: containers.filter { $0.networkNames.contains(network.name) }.map(\.id).sorted())
        }
    }

    public func createVolume(name: String) async throws {
        try await resources.createVolume(name: name, labels: [:])
    }

    /// 停止中のコンテナが使っているボリュームを消すと、そのコンテナを次に起動できなくなるため止める。
    public func deleteVolume(name: String) async throws {
        let users = try await containers.list().filter { $0.volumeNames.contains(name) }.map(\.id).sorted()
        guard users.isEmpty else { throw ResourceError.inUse(name: name, containers: users) }
        try await resources.deleteVolume(name: name)
    }

    public func createNetwork(name: String, subnet: String?) async throws {
        try await resources.createNetwork(name: name, subnet: subnet, isInternal: false, labels: [:])
    }

    public func deleteNetwork(name: String) async throws {
        if try await resources.listNetworks().first(where: { $0.name == name })?.isBuiltin == true {
            throw ResourceError.builtinNetwork(name: name)
        }
        let users = try await containers.list().filter { $0.networkNames.contains(name) }.map(\.id).sorted()
        guard users.isEmpty else { throw ResourceError.inUse(name: name, containers: users) }
        try await resources.deleteNetwork(name: name)
    }
}

/// 資源の作成と削除も、コンテナの操作と同じ操作ログに残す。
public struct ActivityRecordingResourceRuntime: ResourceRuntime {
    private let base: any ResourceRuntime
    private let log: any ActivityLog
    private let actor: ActivityActor

    public init(base: any ResourceRuntime, log: any ActivityLog, actor: ActivityActor) {
        self.base = base
        self.log = log
        self.actor = actor
    }

    public func listVolumes() async throws -> [VolumeSummary] { try await base.listVolumes() }
    public func listNetworks() async throws -> [NetworkSummary] { try await base.listNetworks() }

    public func createVolume(name: String, labels: [String: String]) async throws {
        try await record(.createVolume, target: name) { try await base.createVolume(name: name, labels: labels) }
    }

    public func deleteVolume(name: String) async throws {
        try await record(.deleteVolume, target: name) { try await base.deleteVolume(name: name) }
    }

    public func createNetwork(name: String, subnet: String?, isInternal: Bool, labels: [String: String]) async throws {
        try await record(.createNetwork, target: name, detail: subnet) {
            try await base.createNetwork(name: name, subnet: subnet, isInternal: isInternal, labels: labels)
        }
    }

    public func deleteNetwork(name: String) async throws {
        try await record(.deleteNetwork, target: name) { try await base.deleteNetwork(name: name) }
    }

    private func record(_ action: ActivityAction, target: String, detail: String? = nil, operation: () async throws -> Void) async throws {
        do {
            try await operation()
            await log.append(ActivityEvent(actor: actor, action: action, target: target, detail: detail))
        } catch {
            await log.append(ActivityEvent(actor: actor, action: action, target: target, detail: detail, isSuccess: false, errorMessage: "\(error)"))
            throw error
        }
    }
}
