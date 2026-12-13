import CryptoKit
import Foundation
import ComposeKit
import RuntimeKit

/// 状態ファイルを持たず、ランタイム上のラベルを唯一の正とする。GUIやエージェントが別経路で操作しても食い違わないようにするため。
public enum ComposeLabel {
    public static let project = "pier.compose.project"
    public static let service = "pier.compose.service"
    /// compose_down はファイルを受け取らないため、停止順に必要な依存関係もラベルに残す（カンマ区切り）。
    public static let dependsOn = "pier.compose.depends_on"
    /// 再起動はファイルを持たない常駐アプリが行うため、restart もラベルに残す。
    public static let restart = "pier.compose.restart"
    /// up のたびに設定を比べ、変わったコンテナだけ作り直すための目印。
    public static let configHash = "pier.compose.config_hash"
    /// エージェントが作ったものにだけ付ける。ないものは人のものとみなし、判断できないときに安全側へ倒す。
    public static let owner = "pier.compose.owner"
    /// /etc/hosts の書き直しはファイルを持たない常駐アプリも行うため、ネットワークごとの別名もラベルに残す。
    /// 形式は `<ネットワーク>:<別名>,<別名>;<ネットワーク>:...`。apple/container は値に = のあるラベルを拒否する。
    public static let networkAliases = "pier.compose.network_aliases"
}

public enum ComposeError: Error, Equatable {
    case missingImage(service: String)
    case invalidServiceName(String)
    case relativeHostPath(service: String, path: String)
    case sharedNamedVolume(volume: String, services: [String])
    case buildNotAllowed(service: String)
    case missingHealthcheck(service: String, dependent: String)
    case unhealthy(service: String)
    case failedToComplete(service: String, exitCode: Int32)
    case completionTimedOut(service: String)
    /// 動いているコンテナに古い「名前 → IP」の行が残り、IP が使い回されると別のコンテナに届くため、成功にはしない。
    case hostsUpdateFailed(failures: [HostsUpdateFailure])
    case invalidNetworkName(String)
    case invalidNetworkAlias(service: String, alias: String)
    case undefinedNetwork(service: String, network: String)
    case externalNetworkNotFound(network: String)
    /// 同じ名前のネットワークを別のプロジェクトや手作業で作っていた。使うと down で消してしまうので止める。
    case networkNameConflict(network: String)
    case tooManyNetworks(count: Int, limit: Int)
    case externalNetworkNotAllowed(network: String)
    /// 既存のネットワークと internal の指定が違う。そのまま使うと、外に出られないはずのサービスが出られてしまう。
    case networkSettingsChanged(network: String)
    /// ネットワークを作る手段を渡されていない。
    case networkManagementUnavailable
    /// エージェントが作ったものではないプロジェクトを、エージェントが承認なしで変えようとした。
    case projectNotOwnedByAgent(project: String)
    case volumeNotAvailableToAgent(volume: String)
}

public struct HostsUpdateFailure: Sendable, Equatable {
    public var containerID: String
    public var reason: String

    public init(containerID: String, reason: String) {
        self.containerID = containerID
        self.reason = reason
    }
}

public enum ComposeEvent: Sendable, Equatable {
    case created(service: String, containerID: String)
    case recreated(service: String, containerID: String)
    case started(service: String, containerID: String)
    case alreadyRunning(service: String, containerID: String)
    case stopped(containerID: String)
    case deleted(containerID: String)
    case built(service: String, tag: String)
    case waitingUntilHealthy(service: String)
    case healthy(service: String)
    case waitingUntilCompleted(service: String)
    case completed(service: String)
    case volumeInitialized(volume: String)
    /// 新しいボリュームにイメージの中身を写せなかった。ボリュームは空（root 所有）のまま起動を続ける。
    case volumeInitializationFailed(volume: String, reason: String)
    case networkCreated(network: String)
    case networkDeleted(network: String)
}

public struct ComposeOrchestrator: Sendable {
    public typealias EventHandler = @Sendable (ComposeEvent) async -> Void
    public typealias Sleeper = @Sendable (Duration) async throws -> Void

    private let runtime: any ContainerRuntime
    private let builder: (any ImageBuilder)?
    /// nil なら新しい名前付きボリュームの初期化をしない（作成は apple/container に任せる）。
    let resources: (any ResourceRuntime)?
    private let sleep: Sleeper
    /// nil なら上限なし。ネットワークごとに /24 を 1 つ使うため、エージェントからの up では数を絞る。
    let maxNetworksPerProject: Int?
    /// 既存のネットワークにつなぐと、利用者が分けておいたコンテナに届いてしまう。エージェントからの up では許さない。
    let allowsExternalNetworks: Bool
    let access: ComposeAccess
    private let completionTimeout: Duration

    public init(
        runtime: any ContainerRuntime,
        builder: (any ImageBuilder)? = nil,
        resources: (any ResourceRuntime)? = nil,
        maxNetworksPerProject: Int? = nil,
        allowsExternalNetworks: Bool = true,
        access: ComposeAccess = .user,
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) },
        completionTimeout: Duration = ComposeOrchestrator.maxHealthWait
    ) {
        self.runtime = runtime
        self.builder = builder
        self.resources = resources
        self.maxNetworksPerProject = maxNetworksPerProject
        self.allowsExternalNetworks = allowsExternalNetworks
        self.access = access
        self.sleep = sleep
        self.completionTimeout = completionTimeout
    }

    public static func defaultImageTag(projectName: String, service: String) -> String {
        "\(containerID(projectName: projectName, service: service)):latest"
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
        try Self.validateBeforeStartup(project, projectName: projectName, allowsBuild: builder != nil)
        let networkNames = try Self.resolveNetworkNames(project, projectName: projectName)
        let specs = try Dictionary(uniqueKeysWithValues: project.services.map { name, service in
            (name, try makeSpec(service, serviceName: name, projectName: projectName, networkNames: networkNames))
        })
        let stages = try StartupPlanner.plan(project)
        let containers = try await ps(projectName: projectName)
        try await requireProjectAccess(projectName: projectName, containers: containers)
        try await requireVolumeAccess(for: Array(specs.values), projectName: projectName, containers: containers)
        try await ensureNetworks(for: project, projectName: projectName, networkNames: networkNames, onEvent: onEvent)
        let existing = Dictionary(uniqueKeysWithValues: containers.map { ($0.id, $0) })

        let completionGated = Set(project.services.values.flatMap(\.completedDependencies))

        for stage in stages {
            // 同じ段のサービスは互いに依存しないので並列に起動し、VM起動待ちを重ねない
            let exitWaiters = try await withThrowingTaskGroup(of: (String, ExitCodeWaiter?).self) { group in
                for serviceName in stage {
                    let spec = specs[serviceName]!
                    let build = project.services[serviceName]?.build
                    let waitsForExit = completionGated.contains(serviceName)
                    group.addTask {
                        let waiter = try await ensureRunning(
                            spec, serviceName: serviceName, build: build, existing: existing[spec.id], waitsForExit: waitsForExit, onEvent: onEvent
                        )
                        return (serviceName, waiter)
                    }
                }
                return try await group.reduce(into: [String: ExitCodeWaiter]()) { waiters, entry in
                    if let waiter = entry.1 { waiters[entry.0] = waiter }
                }
            }
            // 次の段のサービスが起動直後に依存先を名前で引けるよう、段ごとに書き直す
            try await updateHosts(projectName: projectName)
            try await waitUntilHealthy(stage.filter(healthGated(by: project).contains), in: project, specs: specs, onEvent: onEvent)
            try await waitUntilCompleted(exitWaiters, onEvent: onEvent)
        }
    }

    /// コンテナに触れる前に分かる誤りをまとめて調べる。check も同じ判定を使い、up が断るものと食い違わないようにする。
    static func validateBeforeStartup(_ project: ComposeProject, projectName: String, allowsBuild: Bool) throws {
        // サービス名はコンテナIDと --label の値にそのまま入るため、apple/containerのID規則に合うものだけを通す
        if let invalidName = project.services.keys.sorted().first(where: { !isValidServiceName($0) }) {
            throw ComposeError.invalidServiceName(invalidName)
        }
        try validateImages(project, allowsBuild: allowsBuild)
        try validateHealthDependencies(project)
        try validateVolumeSharing(project)
        _ = try resolveNetworkNames(project, projectName: projectName)
    }

    private static func validateImages(_ project: ComposeProject, allowsBuild: Bool) throws {
        for (name, service) in project.services.sorted(by: { $0.key < $1.key }) {
            if service.build != nil && !allowsBuild { throw ComposeError.buildNotAllowed(service: name) }
            if service.image == nil && service.build == nil { throw ComposeError.missingImage(service: name) }
        }
    }

    static func validateHealthDependencies(_ project: ComposeProject) throws {
        for (dependent, service) in project.services.sorted(by: { $0.key < $1.key }) {
            if let missing = service.healthyDependencies.sorted().first(where: { project.services[$0]?.healthcheck == nil }) {
                throw ComposeError.missingHealthcheck(service: missing, dependent: dependent)
            }
        }
    }

    /// どれかのサービスから service_healthy で待たれているサービス。待たれていない healthcheck は起動を遅らせない。
    private func healthGated(by project: ComposeProject) -> Set<String> {
        Set(project.services.values.flatMap(\.healthyDependencies))
    }

    private func waitUntilHealthy(_ serviceNames: [String], in project: ComposeProject, specs: [String: ContainerSpec], onEvent: @escaping EventHandler) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for name in serviceNames {
                guard let check = project.services[name]?.healthcheck, let id = specs[name]?.id else { continue }
                group.addTask {
                    await onEvent(.waitingUntilHealthy(service: name))
                    try await pollHealth(containerID: id, serviceName: name, check: check)
                    await onEvent(.healthy(service: name))
                }
            }
            try await group.waitForAll()
        }
    }

    private func waitUntilCompleted(_ waiters: [String: ExitCodeWaiter], onEvent: @escaping EventHandler) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (name, waiter) in waiters {
                group.addTask {
                    await onEvent(.waitingUntilCompleted(service: name))
                    let exitCode = try await waitForExitCode(of: name, waiter)
                    guard exitCode == 0 else { throw ComposeError.failedToComplete(service: name, exitCode: exitCode) }
                    await onEvent(.completed(service: name))
                }
            }
            try await group.waitForAll()
        }
    }

    /// 終わらないジョブで up が返らなくならないよう、service_healthy と同じ上限で打ち切る。ジョブ自体は止めない。
    private func waitForExitCode(of serviceName: String, _ waiter: @escaping ExitCodeWaiter) async throws -> Int32 {
        try await withThrowingTaskGroup(of: Int32?.self) { group in
            group.addTask { try await waiter() }
            group.addTask {
                try await Task.sleep(for: completionTimeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let exitCode = try await group.next() ?? nil else {
                throw ComposeError.completionTimedOut(service: serviceName)
            }
            return exitCode
        }
    }

    /// 設定値どおりだと何時間も up が返らない書き方ができるため、待ち全体と1回の判定に上限を設ける。
    /// 0 を許すと経過時間が進まずループが終わらなくなるため、下限も設ける。
    public static let maxHealthWait: Duration = .seconds(15 * 60)
    static let healthCheckTimeoutRange: ClosedRange<Duration> = .seconds(1)...(.seconds(5 * 60))
    static let minHealthCheckInterval: Duration = .milliseconds(100)

    private func pollHealth(containerID: String, serviceName: String, check: ComposeHealthcheck) async throws {
        var limitedCheck = check
        limitedCheck.timeout = check.timeout.clamped(to: Self.healthCheckTimeoutRange)
        limitedCheck.interval = max(check.interval, Self.minHealthCheckInterval)
        limitedCheck.startPeriod = min(check.startPeriod, Self.maxHealthWait)
        // 設定値の積み上げは exec が timeout を超えて長引いた場合を数えないので、実際の時計でも締め切りを見る
        let realDeadline = ContinuousClock.now + Self.maxHealthWait
        var failures = 0
        var elapsed = Duration.zero
        while true {
            if try await isHealthy(containerID: containerID, check: limitedCheck) { return }
            if elapsed >= limitedCheck.startPeriod {
                failures += 1
                if failures >= limitedCheck.retries { throw ComposeError.unhealthy(service: serviceName) }
            }
            elapsed += limitedCheck.interval + limitedCheck.timeout
            if elapsed >= Self.maxHealthWait || ContinuousClock.now >= realDeadline {
                throw ComposeError.unhealthy(service: serviceName)
            }
            try await sleep(limitedCheck.interval)
        }
    }

    private func isHealthy(containerID: String, check: ComposeHealthcheck) async throws -> Bool {
        do {
            let result = try await runtime.exec(id: containerID, command: check.command, timeout: check.timeout)
            return result.exitCode == 0 && !result.isTimedOut
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 起動直後はコマンドが見つからない・プロセスを作れないなどで失敗しうる。Docker と同じく1回の不合格として数える
            return false
        }
    }

    public func ps(projectName: String) async throws -> [ContainerSummary] {
        try await runtime.list()
            .filter { $0.labels[ComposeLabel.project] == projectName }
            .sorted { $0.id < $1.id }
    }

    public func down(projectName: String, onEvent: @escaping EventHandler = { _ in }) async throws {
        var remaining = try await ps(projectName: projectName)
        try await requireProjectAccess(projectName: projectName, containers: remaining)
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
        // コンテナがつながったままだと消せないので、全部消した後に消す。ラベルのないもの（external など）には触れない
        guard let resources else { return }
        for network in try await resources.listNetworks() where network.labels[ComposeLabel.project] == projectName {
            // 確かめた後に人が作ったネットワークは残す
            if access == .agent && !Self.isOwnedByAgent(network.labels) { continue }
            try await resources.deleteNetwork(name: network.name)
            await onEvent(.networkDeleted(network: network.name))
        }
    }

    private static let hostsPath = "/etc/hosts"
    private static let maxHostsFileBytes = 1 << 20

    /// apple/container には --add-host もサービス名の DNS もないため、各コンテナの /etc/hosts に直接書く。
    /// 再起動で IP が変わったときに、プロジェクト内の全コンテナの /etc/hosts を書き直す。
    public func refreshHosts(projectName: String) async throws {
        try await updateHosts(projectName: projectName)
    }

    private func updateHosts(projectName: String) async throws {
        let running = try await ps(projectName: projectName).filter { $0.status == .running }

        let failures = await withTaskGroup(of: HostsUpdateFailure?.self) { group in
            for container in running {
                group.addTask { () -> HostsUpdateFailure? in
                    let existing: String
                    do {
                        existing = String(decoding: try await runtime.readFile(id: container.id, path: Self.hostsPath, maxBytes: Self.maxHostsFileBytes), as: UTF8.self)
                    } catch {
                        // 読み取りは中で head を動かすため、distroless のようにコマンドのないイメージでは失敗する。
                        // 書き込みは exec を使わずにできるので、元の内容なしで書く（localhost は HostsFile が補う）
                        existing = ""
                    }
                    let merged = HostsFile.merging(existing, entries: Self.hostsEntries(for: container, among: running))
                    guard merged != existing else { return nil }
                    do {
                        try await runtime.writeFile(id: container.id, path: Self.hostsPath, contents: Data(merged.utf8))
                    } catch ContainerRuntimeError.notRunning {
                        // 一覧を取った後に止まったコンテナには書けない。起動し直せば Pier が書き直すので飛ばす
                        // （止まった直後は一覧がまだ running を返すことがあり、一覧での確かめ直しは当てにならない）
                        return nil
                    } catch {
                        // 1つの失敗で残りを止めると、書けたはずのコンテナまで古い行のままになるので、全部試してからまとめて返す
                        return HostsUpdateFailure(containerID: container.id, reason: String(describing: error))
                    }
                    return nil
                }
            }
            return await group.reduce(into: [HostsUpdateFailure]()) { failures, failure in
                if let failure { failures.append(failure) }
            }
        }
        guard failures.isEmpty else {
            throw ComposeError.hostsUpdateFailed(failures: failures.sorted { $0.containerID < $1.containerID })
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

    /// まとめて起動するものを、一緒に起動する依存先がすべて前の段階に入るよう分ける。
    /// 一緒に起動しない依存先は動いているか人が止めたものなので待たない。
    public static func startupStages(_ containers: [ContainerSummary]) -> [[ContainerSummary]] {
        func serviceKey(project: String, service: String) -> String { "\(project)/\(service)" }
        func dependencyKeys(of container: ContainerSummary) -> [String] {
            guard let project = container.labels[ComposeLabel.project] else { return [] }
            return (container.labels[ComposeLabel.dependsOn] ?? "").split(separator: ",").map { serviceKey(project: project, service: String($0)) }
        }

        var remaining = containers
        var stages: [[ContainerSummary]] = []
        while !remaining.isEmpty {
            let waitingKeys = Set(remaining.compactMap { container in
                container.labels[ComposeLabel.project].flatMap { project in
                    container.labels[ComposeLabel.service].map { serviceKey(project: project, service: $0) }
                }
            })
            let ready = remaining.filter { dependencyKeys(of: $0).allSatisfy { !waitingKeys.contains($0) } }
            // ラベルが手で書き換えられて循環した場合でも起動できなくならないよう、残りを一度に起動する
            let stage = ready.isEmpty ? remaining : ready
            stages.append(stage)
            let stageIDs = Set(stage.map(\.id))
            remaining.removeAll { stageIDs.contains($0.id) }
        }
        return stages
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
        build: ComposeBuild?,
        existing: ContainerSummary?,
        waitsForExit: Bool,
        onEvent: @escaping EventHandler
    ) async throws -> ExitCodeWaiter? {
        var existing = existing
        let isRecreating = existing.map { Self.isOutdated($0, comparedTo: spec) } ?? false
        if let outdated = existing, isRecreating {
            if outdated.status == .running {
                try await runtime.stop(id: spec.id)
            }
            try await runtime.delete(id: spec.id)
            existing = nil
        }
        if existing?.status == .running {
            await onEvent(.alreadyRunning(service: serviceName, containerID: spec.id))
            guard waitsForExit else { return nil }
            return { try await runtime.waitForExit(id: spec.id) }
        }
        if existing == nil {
            // そのまま使い続けるコンテナにはビルドしても反映されないので、作るときだけビルドする
            if let build, let builder {
                try await builder.build(build, tag: spec.image)
                await onEvent(.built(service: serviceName, tag: spec.image))
            }
            if let resources {
                try await VolumeInitializer(runtime: runtime, resources: resources).initializeNewVolumes(for: spec, onEvent: onEvent)
            }
            try await runtime.create(spec)
            await onEvent(isRecreating ? .recreated(service: serviceName, containerID: spec.id) : .created(service: serviceName, containerID: spec.id))
        }
        var waiter: ExitCodeWaiter?
        if waitsForExit {
            waiter = try await runtime.startWaitingForExit(id: spec.id)
        } else {
            try await runtime.start(id: spec.id)
        }
        await onEvent(.started(service: serviceName, containerID: spec.id))
        return waiter
    }

    /// ハッシュのないコンテナは以前の Pier が作ったもので、変わったか分からない。作り直すと中のファイルが消えるので触らない。
    private static func isOutdated(_ container: ContainerSummary, comparedTo spec: ContainerSpec) -> Bool {
        guard let currentHash = container.labels[ComposeLabel.configHash] else { return false }
        return currentHash != spec.labels[ComposeLabel.configHash]
    }

    /// 辞書の並びや Swift の版で値が揺れないよう、並べ替えた文字列から作る。
    static func configHash(of spec: ContainerSpec) -> String {
        var labels = spec.labels
        labels[ComposeLabel.configHash] = nil
        var fields: [String] = [
            "id=\(spec.id)",
            "image=\(spec.image)",
            "ports=\(spec.ports.joined(separator: ","))",
            "environment=\(spec.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\u{0}"))",
            "labels=\(labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\u{0}"))",
            "entrypoint=\(spec.entrypoint ?? "")",
            "arguments=\(spec.arguments.joined(separator: "\u{0}"))",
            "network=\(spec.isNetworkEnabled)",
            "volumes=\(spec.volumes.map(volumeFingerprint).joined(separator: "\u{0}"))",
            "aliases=\(spec.networkAliases.joined(separator: ","))",
            "dnsSearch=\(spec.dnsSearchDomains.joined(separator: ","))",
        ]
        // 指定がないときも足すと、ネットワークを使わない既存のコンテナまで更新後の最初の up で作り直されてしまう
        if !spec.networkNames.isEmpty {
            fields.append("networks=\(spec.networkNames.joined(separator: ","))")
        }
        let digest = SHA256.hash(data: Data(fields.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func volumeFingerprint(_ mount: VolumeMount) -> String {
        let source = switch mount.source {
        case .hostPath(let path): "host:\(path)"
        case .named(let name): "named:\(name)"
        case .anonymous: "anonymous"
        }
        return "\(source)->\(mount.target):\(mount.isReadOnly ? "ro" : "rw")"
    }

    private func makeSpec(_ service: ComposeService, serviceName: String, projectName: String, networkNames: [String: String]) throws -> ContainerSpec {
        var labels = projectLabels(projectName)
        labels[ComposeLabel.service] = serviceName
        let aliasEntries = service.networks.filter { !$0.aliases.isEmpty }.compactMap { network in
            networkNames[network.name].map { "\($0):\(network.aliases.joined(separator: ","))" }
        }
        if !aliasEntries.isEmpty {
            labels[ComposeLabel.networkAliases] = aliasEntries.joined(separator: ";")
        }
        if !service.dependsOn.isEmpty {
            labels[ComposeLabel.dependsOn] = service.dependsOn.sorted().joined(separator: ",")
        }
        if service.restart != .no {
            labels[ComposeLabel.restart] = service.restart.labelValue
        }
        var spec = ContainerSpec(
            id: Self.containerID(projectName: projectName, service: serviceName),
            image: service.image ?? Self.defaultImageTag(projectName: projectName, service: serviceName),
            ports: service.ports,
            environment: service.environment,
            labels: labels,
            arguments: service.command ?? [],
            volumes: try service.volumes.map { try makeMount($0, serviceName: serviceName, projectName: projectName) }
        )
        spec.networkNames = service.networks.compactMap { networkNames[$0.name] }
        // /etc/hosts は起動後にしか書けず、起動直後に接続するプログラムが名前を引けない。
        // DNS の別名なら起動の瞬間から引け、再起動で IP が変わっても追従する（`container system dns create pier` が必要）
        if Self.isDNSLabel(projectName) {
            let domain = "\(projectName).\(Self.dnsDomain)"
            spec.dnsSearchDomains = [domain]
            if Self.isDNSLabel(serviceName.lowercased()) {
                spec.networkAliases = ["\(serviceName.lowercased()).\(domain)"]
            }
        }
        spec.labels[ComposeLabel.configHash] = Self.configHash(of: spec)
        return spec
    }

    static let dnsDomain = "pier"
    private static let maxDNSLabelLength = 63

    private static func isDNSLabel(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= maxDNSLabelLength, name.first != "-", name.last != "-" else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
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

private extension Duration {
    func clamped(to range: ClosedRange<Duration>) -> Duration {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
