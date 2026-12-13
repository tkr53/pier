import PierCore
import RuntimeKit

public struct ComposeProjectGroup: Sendable, Equatable, Identifiable {
    public var name: String
    public var containers: [ContainerSummary]

    public var id: String { name }
}

public struct ContainerSection: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case project(String)
        case sandboxes
        case others
    }

    public var kind: Kind
    public var containers: [ContainerSummary]

    public var id: Kind { kind }

    public var runningCount: Int {
        containers.filter { $0.status == .running }.count
    }
}

/// 状態はラベルにしか持たないので、表示の分類もラベルだけから決める。
public struct ContainerGroups: Sendable, Equatable {
    public var projects: [ComposeProjectGroup] = []
    public var sandboxes: [ContainerSummary] = []
    public var others: [ContainerSummary] = []

    public init() {}

    public init(_ containers: [ContainerSummary]) {
        let sorted = containers.sorted { $0.id < $1.id }
        var byProject: [String: [ContainerSummary]] = [:]
        for container in sorted {
            if let project = container.labels[ComposeLabel.project] {
                byProject[project, default: []].append(container)
            } else if container.labels[SandboxLabel.sandbox] == "true" {
                sandboxes.append(container)
            } else {
                others.append(container)
            }
        }
        projects = byProject.keys.sorted().map { ComposeProjectGroup(name: $0, containers: byProject[$0] ?? []) }
    }

    public var all: [ContainerSummary] {
        projects.flatMap(\.containers) + sandboxes + others
    }

    public var sections: [ContainerSection] {
        let candidates = projects.map { ContainerSection(kind: .project($0.name), containers: $0.containers) }
            + [ContainerSection(kind: .sandboxes, containers: sandboxes), ContainerSection(kind: .others, containers: others)]
        return candidates.filter { !$0.containers.isEmpty }
    }

    public var runningCount: Int {
        all.filter { $0.status == .running }.count
    }
}
