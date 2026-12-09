import Foundation

/// 実デーモンなしで資源の操作をテストするための実装。本物と同じく組み込みの default ネットワークを最初から持つ。
public actor InMemoryResourceRuntime: ResourceRuntime {
    private var volumes: [String: VolumeSummary] = [:]
    private var networks: [String: NetworkSummary] = [
        NetworkSummary.defaultName: NetworkSummary(
            name: NetworkSummary.defaultName, ipv4Subnet: "192.168.64.0/24", ipv4Gateway: "192.168.64.1",
            isBuiltin: true, createdAt: Date(timeIntervalSince1970: 0)
        ),
    ]

    public init() {}

    public func listVolumes() -> [VolumeSummary] {
        volumes.values.sorted { $0.name < $1.name }
    }

    public func createVolume(name: String, labels: [String: String]) throws {
        guard volumes[name] == nil else { throw ResourceRuntimeError.alreadyExists(name: name) }
        volumes[name] = VolumeSummary(name: name, createdAt: Date(), labels: labels)
    }

    public func deleteVolume(name: String) throws {
        guard volumes.removeValue(forKey: name) != nil else { throw ResourceRuntimeError.notFound(name: name) }
    }

    public func listNetworks() -> [NetworkSummary] {
        networks.values.sorted { $0.name < $1.name }
    }

    public func createNetwork(name: String, subnet: String?, isInternal: Bool, labels: [String: String]) throws {
        guard networks[name] == nil else { throw ResourceRuntimeError.alreadyExists(name: name) }
        networks[name] = NetworkSummary(name: name, ipv4Subnet: subnet, isInternal: isInternal, createdAt: Date(), labels: labels)
    }

    public func deleteNetwork(name: String) throws {
        guard networks.removeValue(forKey: name) != nil else { throw ResourceRuntimeError.notFound(name: name) }
    }
}
