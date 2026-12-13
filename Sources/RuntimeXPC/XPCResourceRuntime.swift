import ContainerAPIClient
import ContainerResource
import ContainerizationExtras
import Foundation
import RuntimeKit

/// apple/container のボリュームとネットワークを XPC で操作する。作成の既定値は本家 CLI の `volume create`・`network create` に合わせる。
public struct XPCResourceRuntime: ResourceRuntime {
    private static let networkPlugin = "container-network-vmnet"
    private let networkClient = ReconnectingClient { NetworkClient() }

    public init() {}

    public func listVolumes() async throws -> [VolumeSummary] {
        try await ClientVolume.list().map { volume in
            VolumeSummary(
                name: volume.name,
                driver: volume.driver,
                createdAt: volume.creationDate,
                labels: volume.labels,
                capacityBytes: volume.sizeInBytes,
                usedBytes: Self.usedBytes(ofImageAt: volume.source)
            )
        }
        .sorted { $0.name < $1.name }
    }

    /// ボリュームは上限サイズの疎なイメージなので、ファイルの大きさではなく割り当て済みのブロック量を読む。
    /// 使用量は表示用で一覧を止めるほどではないため、読めなければ nil にする。
    static func usedBytes(ofImageAt path: String) -> UInt64? {
        let values = try? URL(filePath: path).resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        return values?.totalFileAllocatedSize.map(UInt64.init)
    }

    public func createVolume(name: String, labels: [String: String]) async throws {
        _ = try await ClientVolume.create(name: name, labels: labels)
    }

    public func deleteVolume(name: String) async throws {
        try await ClientVolume.delete(name: name)
    }

    public func listNetworks() async throws -> [NetworkSummary] {
        try await networkClient.run { try await $0.list() }.map { network in
            NetworkSummary(
                name: network.name,
                ipv4Subnet: network.status.ipv4Subnet.description,
                ipv4Gateway: network.status.ipv4Gateway.description,
                isBuiltin: network.isBuiltin,
                isInternal: network.configuration.mode == .hostOnly,
                createdAt: network.configuration.creationDate,
                labels: network.configuration.labels.dictionary
            )
        }
        .sorted { $0.name < $1.name }
    }

    public func createNetwork(name: String, subnet: String?, isInternal: Bool, labels: [String: String]) async throws {
        let configuration = try NetworkConfiguration(
            name: name,
            mode: isInternal ? .hostOnly : .nat,
            ipv4Subnet: try subnet.map { try CIDRv4($0) },
            labels: try ResourceLabels(labels),
            plugin: Self.networkPlugin
        )
        _ = try await networkClient.run { try await $0.create(configuration: configuration) }
    }

    public func deleteNetwork(name: String) async throws {
        try await networkClient.run { try await $0.delete(id: name) }
    }
}
