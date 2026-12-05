import ComposeKit
import RuntimeKit

/// 状態ファイルを持たず、ランタイム上のラベルを唯一の正とする。GUIやエージェントが別経路で操作しても食い違わないようにするため。
public enum ComposeLabel {
    public static let project = "pier.compose.project"
    public static let service = "pier.compose.service"
}

public enum ComposeError: Error, Equatable {
    case missingImage(service: String)
    case invalidServiceName(String)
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
        let stages = try StartupPlanner.plan(project)
        let existing = Dictionary(uniqueKeysWithValues: try await ps(projectName: projectName).map { ($0.id, $0) })

        for stage in stages {
            // 同じ段のサービスは互いに依存しないので並列に起動し、VM起動待ちを重ねない
            try await withThrowingTaskGroup(of: Void.self) { group in
                for serviceName in stage {
                    let spec = makeSpec(project.services[serviceName]!, serviceName: serviceName, projectName: projectName)
                    group.addTask {
                        try await ensureRunning(spec, serviceName: serviceName, existing: existing[spec.id], onEvent: onEvent)
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    public func ps(projectName: String) async throws -> [ContainerSummary] {
        try await runtime.list()
            .filter { $0.labels[ComposeLabel.project] == projectName }
            .sorted { $0.id < $1.id }
    }

    public func down(projectName: String, onEvent: @escaping EventHandler = { _ in }) async throws {
        let containers = try await ps(projectName: projectName)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for container in containers {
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

    private func makeSpec(_ service: ComposeService, serviceName: String, projectName: String) -> ContainerSpec {
        ContainerSpec(
            id: Self.containerID(projectName: projectName, service: serviceName),
            image: service.image ?? "",
            ports: service.ports,
            environment: service.environment,
            labels: [ComposeLabel.project: projectName, ComposeLabel.service: serviceName]
        )
    }
}
