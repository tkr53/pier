import Foundation
import ComposeKit
import RuntimeKit

/// 状態ファイルを持たず、ランタイム上のラベルを唯一の正とする。GUIやエージェントが別経路で操作しても食い違わないようにするため。
public enum ComposeLabel {
    public static let project = "pier.compose.project"
    public static let service = "pier.compose.service"
    /// compose_down はファイルを受け取らないため、停止順に必要な依存関係もラベルに残す（カンマ区切り）。
    public static let dependsOn = "pier.compose.depends_on"
}

public enum ComposeError: Error, Equatable {
    case missingImage(service: String)
    case invalidServiceName(String)
    case relativeHostPath(service: String, path: String)
    case sharedNamedVolume(volume: String, services: [String])
}

public enum ComposeEvent: Sendable, Equatable {
    case created(service: String, containerID: String)
    case started(service: String, containerID: String)
    case alreadyRunning(service: String, containerID: String)
    case stopped(containerID: String)
    case deleted(containerID: String)
}

public struct ComposeOrchestrator: Sendable {
    public typealias EventHandler = @Sendable (ComposeEvent) async -> Void

    private let runtime: any ContainerRuntime

    public init(runtime: any ContainerRuntime) {
        self.runtime = runtime
    }

    public static func normalizeProjectName(_ raw: String) -> String {
        String(raw.lowercased().filter { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "_" || $0 == "-" })
    }

    public static func containerID(projectName: String, service: String) -> String {
        "\(projectName)-\(service)"
    }

    static func isValidServiceName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9_.-]*/#) != nil
    }

    public func up(
        _ project: ComposeProject,
        projectName: String,
        onEvent: @escaping EventHandler = { _ in }
    ) async throws {
        // サービス名はコンテナIDと --label の値にそのまま入るため、apple/containerのID規則に合うものだけを通す
        if let invalidName = project.services.keys.sorted().first(where: { !Self.isValidServiceName($0) }) {
            throw ComposeError.invalidServiceName(invalidName)
        }
        if let serviceWithoutImage = project.services.keys.sorted().first(where: { project.services[$0]?.image == nil }) {
            throw ComposeError.missingImage(service: serviceWithoutImage)
        }
        try Self.validateVolumeSharing(project)
        let specs = try Dictionary(uniqueKeysWithValues: project.services.map { name, service in
            (name, try makeSpec(service, serviceName: name, projectName: projectName))
        })
        let stages = try StartupPlanner.plan(project)
        let existing = Dictionary(uniqueKeysWithValues: try await ps(projectName: projectName).map { ($0.id, $0) })

        for stage in stages {
            // 同じ段のサービスは互いに依存しないので並列に起動し、VM起動待ちを重ねない
            try await withThrowingTaskGroup(of: Void.self) { group in
                for serviceName in stage {
                    let spec = specs[serviceName]!
                    group.addTask {
                        try await ensureRunning(spec, serviceName: serviceName, existing: existing[spec.id], onEvent: onEvent)
                    }
                }
                try await group.waitForAll()
            }
            // 次の段のサービスが起動直後に依存先を名前で引けるよう、段ごとに書き直す
            try await updateHosts(projectName: projectName)
        }
    }

    public func ps(projectName: String) async throws -> [ContainerSummary] {
        try await runtime.list()
            .filter { $0.labels[ComposeLabel.project] == projectName }
            .sorted { $0.id < $1.id }
    }

    public func down(projectName: String, onEvent: @escaping EventHandler = { _ in }) async throws {
        var remaining = try await ps(projectName: projectName)
        while !remaining.isEmpty {
            let stage = Self.nextShutdownStage(remaining)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for container in stage {
                    group.addTask {
                        if container.status == .running {
                            try await runtime.stop(id: container.id)
                            await onEvent(.stopped(containerID: container.id))
                        }
                        try await runtime.delete(id: container.id)
                        await onEvent(.deleted(containerID: container.id))
                    }
                }
                try await group.waitForAll()
            }
            let stoppedIDs = Set(stage.map(\.id))
            remaining.removeAll { stoppedIDs.contains($0.id) }
        }
    }

    private static let hostsPath = "/etc/hosts"
    private static let maxHostsFileBytes = 1 << 20

    /// apple/container には --add-host もサービス名の DNS もないため、各コンテナの /etc/hosts に直接書く。
    private func updateHosts(projectName: String) async throws {
        let running = try await ps(projectName: projectName).filter { $0.status == .running }
        let entries = running.compactMap { container -> (service: String, address: String)? in
            guard let service = container.labels[ComposeLabel.service], let address = container.ipv4Address else { return nil }
            return (service, address)
        }
        .sorted { $0.service < $1.service }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for container in running {
                group.addTask {
                    let existing: String
                    do {
                        existing = String(decoding: try await runtime.readFile(id: container.id, path: Self.hostsPath, maxBytes: Self.maxHostsFileBytes), as: UTF8.self)
                    } catch ContainerRuntimeError.fileNotFound {
                        existing = ""
                    }
                    let merged = HostsFile.merging(existing, entries: entries)
                    guard merged != existing else { return }
                    try await runtime.writeFile(id: container.id, path: Self.hostsPath, contents: Data(merged.utf8))
                }
            }
            try await group.waitForAll()
        }
    }

    /// apple/container の名前付きボリュームはブロックデバイスで、同時に1台の VM にしか接続できない。
    /// 起動途中で VZ の分かりにくいエラーになる前に、設定の段階で知らせる。
    static func validateVolumeSharing(_ project: ComposeProject) throws {
        var servicesByVolume: [String: Set<String>] = [:]
        for (serviceName, service) in project.services {
            for volume in service.volumes {
                if case .named(let name) = volume.source { servicesByVolume[name, default: []].insert(serviceName) }
            }
        }
        if let (volume, services) = servicesByVolume.sorted(by: { $0.key < $1.key }).first(where: { $0.value.count > 1 }) {
            throw ComposeError.sharedNamedVolume(volume: volume, services: services.sorted())
        }
    }

    /// 残っているどのコンテナからも依存されていないものを先に止める。起動の逆順になる。
    static func nextShutdownStage(_ containers: [ContainerSummary]) -> [ContainerSummary] {
        let neededServices = Set(containers.flatMap { container in
            (container.labels[ComposeLabel.dependsOn] ?? "").split(separator: ",").map(String.init)
        })
        let stage = containers.filter { !neededServices.contains($0.labels[ComposeLabel.service] ?? "") }
        // ラベルが手で書き換えられて循環した場合でも止まらなくならないよう、全部を一度に止める
        return stage.isEmpty ? containers : stage
    }

    private func ensureRunning(
        _ spec: ContainerSpec,
        serviceName: String,
        existing: ContainerSummary?,
        onEvent: @escaping EventHandler
    ) async throws {
        if existing?.status == .running {
            await onEvent(.alreadyRunning(service: serviceName, containerID: spec.id))
            return
        }
        if existing == nil {
            try await runtime.create(spec)
            await onEvent(.created(service: serviceName, containerID: spec.id))
        }
        try await runtime.start(id: spec.id)
        await onEvent(.started(service: serviceName, containerID: spec.id))
    }

    private func makeSpec(_ service: ComposeService, serviceName: String, projectName: String) throws -> ContainerSpec {
        var labels = [ComposeLabel.project: projectName, ComposeLabel.service: serviceName]
        if !service.dependsOn.isEmpty {
            labels[ComposeLabel.dependsOn] = service.dependsOn.sorted().joined(separator: ",")
        }
        return ContainerSpec(
            id: Self.containerID(projectName: projectName, service: serviceName),
            image: service.image ?? "",
            ports: service.ports,
            environment: service.environment,
            labels: labels,
            arguments: service.command ?? [],
            volumes: try service.volumes.map { try makeMount($0, serviceName: serviceName, projectName: projectName) }
        )
    }

    private func makeMount(_ volume: ComposeVolume, serviceName: String, projectName: String) throws -> VolumeMount {
        let source: VolumeMount.Source
        switch volume.source {
        case .hostPath(let path):
            guard path.hasPrefix("/") else { throw ComposeError.relativeHostPath(service: serviceName, path: path) }
            source = .hostPath(path)
        case .named(let name):
            // Docker Compose と同じく、別プロジェクトの同名ボリュームと混ざらないよう接頭辞を付ける
            source = .named("\(projectName)_\(name)")
        case .anonymous:
            source = .anonymous
        }
        return VolumeMount(source: source, target: volume.target, isReadOnly: volume.isReadOnly)
    }
}
