import ComposeKit
import RuntimeKit

extension ComposeOrchestrator {
    /// サービスの networks に書く `default` は、apple/container 組み込みのネットワークを指す。
    static let defaultNetworkKey = "default"

    /// compose 上のネットワーク名から、apple/container 上の名前への対応。何かを作る前に参照と名前をすべて確かめる。
    static func resolveNetworkNames(_ project: ComposeProject, projectName: String) throws -> [String: String] {
        var names = [defaultNetworkKey: NetworkSummary.defaultName]
        for (key, network) in project.networks.sorted(by: { $0.key < $1.key }) where key != defaultNetworkKey {
            let name = network.externalName ?? "\(projectName)_\(key)"
            // 名前はラベルの区切り文字と /etc/hosts の行に入るため、ID と同じ規則に合うものだけを通す
            guard isValidServiceName(key), isValidServiceName(name) else { throw ComposeError.invalidNetworkName(name) }
            names[key] = name
        }
        for (serviceName, service) in project.services.sorted(by: { $0.key < $1.key }) {
            for network in service.networks {
                guard names[network.name] != nil else {
                    throw ComposeError.undefinedNetwork(service: serviceName, network: network.name)
                }
                if let alias = network.aliases.first(where: { !isValidServiceName($0) }) {
                    throw ComposeError.invalidNetworkAlias(service: serviceName, alias: alias)
                }
            }
        }
        return names
    }

    /// 使われるネットワークを用意する。確かめ終わるまで何も作らず、途中で失敗しても半端に作らない。
    func ensureNetworks(
        for project: ComposeProject,
        projectName: String,
        networkNames: [String: String],
        onEvent: @escaping EventHandler
    ) async throws {
        let usedKeys = Set(project.services.values.flatMap { $0.networks.map(\.name) }).subtracting([Self.defaultNetworkKey])
        guard !usedKeys.isEmpty else { return }
        if !allowsExternalNetworks, let externalName = usedKeys.sorted().compactMap({ project.networks[$0]?.externalName }).first {
            throw ComposeError.externalNetworkNotAllowed(network: externalName)
        }
        guard let resources else { throw ComposeError.networkManagementUnavailable }

        let ownedKeys = usedKeys.filter { project.networks[$0]?.externalName == nil }.sorted()
        if let limit = maxNetworksPerProject, ownedKeys.count > limit {
            throw ComposeError.tooManyNetworks(count: ownedKeys.count, limit: limit)
        }
        let existing = Dictionary(uniqueKeysWithValues: try await resources.listNetworks().map { ($0.name, $0) })
        for key in usedKeys.sorted() {
            if let externalName = project.networks[key]?.externalName, existing[externalName] == nil {
                throw ComposeError.externalNetworkNotFound(network: externalName)
            }
        }
        for key in ownedKeys {
            let name = networkNames[key]!
            guard let found = existing[name] else { continue }
            if found.labels[ComposeLabel.project] != projectName {
                throw ComposeError.networkNameConflict(network: name)
            }
            if access == .agent && !Self.isOwnedByAgent(found.labels) {
                throw ComposeError.projectNotOwnedByAgent(project: projectName)
            }
            // つながったコンテナがあると作り直せないので、down からやり直してもらう
            if found.isInternal != (project.networks[key]?.isInternal ?? false) {
                throw ComposeError.networkSettingsChanged(network: name)
            }
        }
        for key in ownedKeys where existing[networkNames[key]!] == nil {
            let name = networkNames[key]!
            try await resources.createNetwork(
                name: name,
                subnet: nil,
                isInternal: project.networks[key]?.isInternal ?? false,
                labels: projectLabels(projectName)
            )
            await onEvent(.networkCreated(network: name))
        }
    }

    /// 別のネットワークの IP には届かないため、container と共通のネットワークにいるサービスだけを、そのネットワーク上の IP で返す。
    static func hostsEntries(for container: ContainerSummary, among running: [ContainerSummary]) -> [HostsFile.Entry] {
        running.compactMap { peer -> HostsFile.Entry? in
            guard let service = peer.labels[ComposeLabel.service],
                  let (network, address) = sharedAddress(of: peer, reachableFrom: container) else { return nil }
            let aliases = network.map { networkAliases(of: peer)[$0] ?? [] } ?? []
            return HostsFile.Entry(names: [service] + aliases, address: address)
        }
        .sorted { $0.names[0] < $1.names[0] }
    }

    private static func sharedAddress(of peer: ContainerSummary, reachableFrom container: ContainerSummary) -> (String?, String)? {
        // つなぎ先を返さないランタイムでは、以前と同じく全員が同じネットワークにいるとみなす
        if container.networkNames.isEmpty && peer.networkNames.isEmpty {
            return peer.ipv4Address.map { (nil, $0) }
        }
        for network in container.networkNames where peer.networkNames.contains(network) {
            if let address = peer.ipv4AddressesByNetwork[network] ?? (peer.ipv4AddressesByNetwork.isEmpty ? peer.ipv4Address : nil) {
                return (network, address)
            }
        }
        return nil
    }

    private static func networkAliases(of container: ContainerSummary) -> [String: [String]] {
        let entries = (container.labels[ComposeLabel.networkAliases] ?? "").split(separator: ";")
        return Dictionary(entries.compactMap { entry in
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            // ラベルは手で書き換えられうる。/etc/hosts の行を壊す文字が入った別名は書かない
            let aliases = parts[1].split(separator: ",").map(String.init).filter(isValidServiceName)
            return (String(parts[0]), aliases)
        }, uniquingKeysWith: { first, _ in first })
    }
}
