import RuntimeKit

/// Compose プロジェクトを誰の権限で操作するか。
public enum ComposeAccess: Sendable, Equatable {
    case user
    /// エージェントが作ったプロジェクトだけを操作でき、作るものにはその印を付ける。
    case agent
    /// 人がその操作を承認したエージェント。印を付けないので、承認した後もプロジェクトは人のもののまま残る。
    case approvedAgent
}

extension ComposeOrchestrator {
    private static let agentOwner = "agent"

    /// プロジェクトのものとして作る資源に付けるラベル。
    func projectLabels(_ projectName: String) -> [String: String] {
        var labels = [ComposeLabel.project: projectName]
        if access == .agent {
            labels[ComposeLabel.owner] = Self.agentOwner
        }
        return labels
    }

    static func isOwnedByAgent(_ labels: [String: String]) -> Bool {
        labels[ComposeLabel.owner] == agentOwner
    }

    /// エージェントが作ったと確かめられないコンテナかネットワークが、プロジェクトに一つでもあるか。
    public func hasUserResources(projectName: String) async throws -> Bool {
        try await hasUserResources(projectName: projectName, containers: try await ps(projectName: projectName))
    }

    private func hasUserResources(projectName: String, containers: [ContainerSummary]) async throws -> Bool {
        if containers.contains(where: { !Self.isOwnedByAgent($0.labels) }) { return true }
        let networks = try await resources?.listNetworks() ?? []
        return networks.contains { $0.labels[ComposeLabel.project] == projectName && !Self.isOwnedByAgent($0.labels) }
    }

    /// containers には、この後の操作が実際に触れる一覧を渡す。取り直すと、確かめていないコンテナに触れることがあるため。
    func requireProjectAccess(projectName: String, containers: [ContainerSummary]) async throws {
        guard access == .agent else { return }
        if try await hasUserResources(projectName: projectName, containers: containers) {
            throw ComposeError.projectNotOwnedByAgent(project: projectName)
        }
    }

    /// 人が down した後もボリュームは残り、プロジェクト名を名乗るだけで中のデータを読み書きできてしまうため、持ち主を確かめる。
    func requireVolumeAccess(for specs: [ContainerSpec], projectName: String, containers: [ContainerSummary]) async throws {
        guard access != .user else { return }
        let names = Set(specs.flatMap { spec in
            spec.volumes.compactMap { mount -> String? in
                guard case .named(let name) = mount.source else { return nil }
                return name
            }
        })
        guard let firstName = names.min() else { return }
        guard let resources else { throw ComposeError.volumeNotAvailableToAgent(volume: firstName) }

        let existing = Dictionary(uniqueKeysWithValues: try await resources.listVolumes().map { ($0.name, $0.labels) })
        // 以前の Pier が作ったボリュームにはラベルがない。プロジェクトのコンテナが使っていれば、そのプロジェクトのものと分かる
        let mountedNames = Set(containers.flatMap(\.volumeNames))
        for name in names.sorted() {
            guard let labels = existing[name] else { continue }
            let belongsToProject = labels[ComposeLabel.project] == projectName
            let isAvailable = access == .agent
                ? belongsToProject && Self.isOwnedByAgent(labels)
                : belongsToProject || mountedNames.contains(name)
            guard isAvailable else { throw ComposeError.volumeNotAvailableToAgent(volume: name) }
        }
    }
}
