import ArgumentParser
import Foundation
import ContainerAPIClient
import ContainerResource
import ContainerXPC
import Logging
import RuntimeKit

/// apple/containerのデーモンとXPCで直接通信する実装。
/// 設定の組み立ては本家CLIの `container run` と同じ `Utility.containerConfigFromFlags` に委ね、ポートやラベルの解釈を本家と一致させる。
public struct XPCContainerRuntime: ContainerRuntime {
    private let client = ReconnectingClient { ContainerClient() }
    private let log = Logger(label: "pier.runtime.xpc")

    public init() {}

    public func list() async throws -> [ContainerSummary] {
        try await client.run { try await $0.list() }.map { snapshot in
            var summary = ContainerSummary(
                id: snapshot.id,
                image: snapshot.configuration.image.reference,
                status: RuntimeKit.ContainerStatus(snapshot.status),
                labels: snapshot.configuration.labels,
                ipv4Address: snapshot.networks.first.map { $0.ipv4Address.address.description }
            )
            summary.volumeNames = snapshot.configuration.mounts.compactMap(\.volumeName)
            summary.networkNames = snapshot.configuration.networks.map(\.network)
            summary.ipv4AddressesByNetwork = Dictionary(
                snapshot.networks.map { ($0.network, $0.ipv4Address.address.description) },
                uniquingKeysWith: { first, _ in first }
            )
            return summary
        }
    }

    public func create(_ spec: ContainerSpec) async throws {
        for volume in spec.volumes { try volume.validate() }
        let systemConfig = try await ClientHealthCheck.loadContainerSystemConfig()
        let (configuration, kernel, initImage) = try await Utility.containerConfigFromFlags(
            id: spec.id,
            image: spec.image,
            arguments: spec.arguments,
            process: try Flags.Process.parse(Self.processArguments(for: spec)),
            management: try Flags.Management.parse(Self.managementArguments(for: spec)),
            resource: try Flags.Resource.parse([]),
            registry: try Flags.Registry.parse([]),
            imageFetch: try Flags.ImageFetch.parse([]),
            containerSystemConfig: systemConfig,
            progressUpdate: { _ in },
            log: log
        )
        try await client.run { try await $0.create(configuration: configuration, kernel: kernel, initImage: initImage) }
    }

    public func start(id: String) async throws {
        let io = try ProcessIO.create(tty: false, interactive: false, detach: true)
        defer { try? io.close() }
        let process = try await client.run { try await $0.bootstrap(id: id, stdio: io.stdio) }
        try await process.start()
        try io.closeAfterStart()
    }

    public func startWaitingForExit(id: String) async throws -> ExitCodeWaiter {
        let io = try ProcessIO.create(tty: false, interactive: false, detach: true)
        defer { try? io.close() }
        let process = try await client.run { try await $0.bootstrap(id: id, stdio: io.stdio) }
        // 終わると apiserver がランタイムごと片付けて終了コードが読めなくなるので、プロセスを動かす前に待ちを送っておく
        let exitCode = AbandonableResult { try await process.wait() }
        try await process.start()
        try io.closeAfterStart()
        return { try await self.exitCode(of: id, from: exitCode) }
    }

    /// ContainerClient は init プロセスの待ちを bootstrap の戻り値としてしか渡さないため、同じ XPC を直接送る。
    public func waitForExit(id: String) async throws -> Int32 {
        let exitCode = AbandonableResult {
            let request = XPCMessage(route: .containerWait)
            request.set(key: .id, value: id)
            request.set(key: .processIdentifier, value: id)
            let reply = try await XPCClient(service: Self.apiServerService).send(request)
            return Int32(reply.int64(key: .exitCode))
        }
        return try await self.exitCode(of: id, from: exitCode)
    }

    private func exitCode(of id: String, from result: AbandonableResult<Int32>) async throws -> Int32 {
        do {
            return try await result.value()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 待ちが届く前に終わっていると、ランタイムが片付けられていて読めない
            log.error("could not read the exit code", metadata: ["id": "\(id)", "error": "\(error)"])
            throw ContainerRuntimeError.exitCodeUnavailable(id: id)
        }
    }

    public func stop(id: String) async throws {
        try await client.run { try await $0.stop(id: id) }
    }

    public func delete(id: String) async throws {
        try await client.run { try await $0.delete(id: id) }
    }

    public func logs(id: String, tailLines: Int) async throws -> [String] {
        // logs(id:) は [コンテナのstdio, ブートログ] を返す
        guard let stdioLog = try await client.run { try await $0.logs(id: id) }.first else { return [] }
        defer { try? stdioLog.close() }
        return try LogTailReader.lastLines(of: stdioLog, count: tailLines)
    }

    public func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
        let output = try await run(id: id, command: command, timeout: timeout, outputLimit: Self.maxExecOutputBytes)
        return ExecResult(
            exitCode: output.exitCode,
            stdout: String(decoding: output.stdout, as: UTF8.self),
            stderr: String(decoding: output.stderr, as: UTF8.self),
            isTimedOut: output.isTimedOut,
            isTruncated: output.isTruncated
        )
    }

    private struct ProcessOutput {
        var exitCode: Int32
        var stdout: Data
        var stderr: Data
        var isTimedOut: Bool
        var isTruncated: Bool
    }

    private func run(id: String, command: [String], timeout: Duration, outputLimit: Int) async throws -> ProcessOutput {
        let snapshot = try await client.run { try await $0.get(id: id) }
        guard snapshot.status == .running else { throw ContainerRuntimeError.notRunning(id: id) }
        guard let executable = command.first else { throw XPCRuntimeError.emptyCommand }

        var configuration = snapshot.configuration.initProcess
        configuration.executable = executable
        configuration.arguments = Array(command.dropFirst())
        configuration.terminal = false

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdout = ProcessOutputCollector(handle: stdoutPipe.fileHandleForReading, limit: outputLimit)
        let stderr = ProcessOutputCollector(handle: stderrPipe.fileHandleForReading, limit: Self.maxExecOutputBytes)
        let process = try await client.run {
            try await $0.createProcess(
                containerId: id,
                processId: UUID().uuidString.lowercased(),
                configuration: configuration,
                stdio: [nil, stdoutPipe.fileHandleForWriting, stderrPipe.fileHandleForWriting]
            )
        }
        try await process.start()
        // 書き込み側はXPCでデーモンに渡し済み。手元の複製を閉じないとEOFが届かない
        try stdoutPipe.fileHandleForWriting.close()
        try stderrPipe.fileHandleForWriting.close()

        let (exitCode, isTimedOut) = try await Self.waitForExit(of: process, timeout: timeout)
        await Self.waitForOutputDrain([stdout, stderr])
        let collectedStdout = stdout.finish()
        let collectedStderr = stderr.finish()
        return ProcessOutput(
            exitCode: exitCode,
            stdout: collectedStdout.data,
            stderr: collectedStderr.data,
            isTimedOut: isTimedOut,
            isTruncated: collectedStdout.isTruncated || collectedStderr.isTruncated
        )
    }

    public func writeFile(id: String, path: String, contents: Data) async throws {
        let temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString)")
        try contents.write(to: temporaryURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        do {
            try await client.run { try await $0.copyIn(id: id, source: temporaryURL.path, destination: path, createParents: true) }
        } catch {
            if await isStopped(id: id, after: error) { throw ContainerRuntimeError.notRunning(id: id) }
            throw error
        }
    }

    /// XPC を通ると止まっていたことが型でなく文章にしか残らないため、文章とコンテナの状態の両方を見る。
    /// 状態だけでは足りない。止まった直後は一覧がまだ running を返すことがある。
    /// 止まっていると扱うと書き込みの失敗を見逃すので、どちらも確かなときだけにする（停止中・不明は含めない）。
    private func isStopped(id: String, after error: any Error) async -> Bool {
        if Self.indicatesNotRunning(error, id: id) { return true }
        do {
            return try await client.run { try await $0.get(id: id) }.status == .stopped
        } catch {
            log.warning("could not check whether the container is running", metadata: ["id": "\(id)", "error": "\(error)"])
            return false
        }
    }

    /// 中のコピーの失敗理由には、エージェントが決めた書き込み先のパスが入りうる。一部の一致ではパスに文言を仕込まれるので、
    /// apple/container 1.7.1 が返す文章全体と一致するときだけにする。文面が変われば失敗として表に出る側に倒れる。
    /// 断る場所は 2 つある。apiserver が止まったと知っていればそこで、まだ知らなければ中のランタイムで断られる。
    static func indicatesNotRunning(_ error: any Error, id: String) -> Bool {
        let refusedByAPIServer = #"internalError: "failed to copy into container \#(id)" (cause: "invalidState: "container \#(id) is not running"")"#
        let refusedByRuntime = #"internalError: "failed to copy into container \#(id)" (cause: "internalError: "failed to copy into container \#(id) (cause: "invalidState: "cannot copyIn: container is not running"")"")"#
        return [refusedByAPIServer, refusedByRuntime].contains(String(describing: error))
    }

    /// copyOutはファイル全体をホストへ転送するため、/dev/zero などを指定されるとホストのディスクを使い切る。
    /// サンドボックス内は信頼できないので事前検査もすり抜けられる。head -c で中で切り詰めてから受け取る。
    public func readFile(id: String, path: String, maxBytes: Int) async throws -> Data {
        let output = try await run(id: id, command: ["head", "-c", String(maxBytes), "--", path], timeout: Self.readFileTimeout, outputLimit: maxBytes)
        guard output.exitCode == 0, !output.isTimedOut else {
            throw ContainerRuntimeError.fileNotFound(id: id, path: path)
        }
        return output.stdout
    }

    public func stats(id: String) async throws -> ContainerMetrics {
        let stats = try await client.run { try await $0.stats(id: id) }
        return ContainerMetrics(
            cpuUsageMicroseconds: stats.cpuUsageUsec,
            memoryUsageBytes: stats.memoryUsageBytes,
            memoryLimitBytes: stats.memoryLimitBytes,
            networkReceivedBytes: stats.networkRxBytes,
            networkSentBytes: stats.networkTxBytes,
            processCount: stats.numProcesses
        )
    }

    private static let apiServerService = "com.apple.container.apiserver"
    private static let maxExecOutputBytes = 64 * 1024
    /// プロセス終了後、パイプに残った出力を読み切るまで待つ上限
    private static let outputDrainGracePeriod: Duration = .seconds(2)
    private static let outputDrainPollInterval: Duration = .milliseconds(20)
    private static let postKillGracePeriod: Duration = .seconds(10)
    private static let readFileTimeout: Duration = .seconds(30)

    /// wait() が返らない場合でも呼び出し元へ戻れるよう、終了待ちのタスクを構造化された並行処理で待たない。
    /// タイムアウトでSIGKILLを送り、それでも終了しなければ猶予の後にエラーで打ち切る。
    private static func waitForExit(of process: any ClientProcess, timeout: Duration) async throws -> (Int32, Bool) {
        let timeoutState = TimeoutState()
        let (exits, continuation) = AsyncThrowingStream<Int32, any Error>.makeStream()
        let waiter = Task {
            do {
                continuation.yield(try await process.wait())
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await timeoutState.markTimedOut()
            do {
                try await process.kill(SIGKILL)
            } catch {
                FileHandle.standardError.write(Data("pier: failed to kill timed-out process: \(error)\n".utf8))
            }
            try await Task.sleep(for: postKillGracePeriod)
            continuation.finish(throwing: XPCRuntimeError.processDidNotExitAfterKill)
        }
        defer {
            waiter.cancel()
            watchdog.cancel()
        }
        for try await exitCode in exits {
            return (exitCode, await timeoutState.isTimedOut)
        }
        throw XPCRuntimeError.processWaitEnded
    }

    private static func waitForOutputDrain(_ collectors: [ProcessOutputCollector]) async {
        let deadline = ContinuousClock.now + outputDrainGracePeriod
        while ContinuousClock.now < deadline, !collectors.allSatisfy(\.isFinished) {
            try? await Task.sleep(for: outputDrainPollInterval)
        }
    }

    static func processArguments(for spec: ContainerSpec) -> [String] {
        var arguments = spec.environment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        if let user = spec.user {
            arguments += ["--user", user]
        }
        return arguments
    }

    static func managementArguments(for spec: ContainerSpec) -> [String] {
        var arguments = ["--name", spec.id]
        if let entrypoint = spec.entrypoint {
            arguments += ["--entrypoint", entrypoint]
        }
        if !spec.isNetworkEnabled {
            arguments += ["--network", NetworkClient.noNetworkName]
        } else {
            // apple/container は同じ別名を 2 つのネットワークに付けると起動を拒否するので、最初のネットワークにだけ付ける
            let aliasOptions = spec.networkAliases.map { ",alias=\($0)" }.joined()
            let networks = spec.networkNames.isEmpty ? [NetworkClient.defaultNetworkName] : spec.networkNames
            for (index, network) in networks.enumerated() {
                let options = index == 0 ? aliasOptions : ""
                // 別名のない default だけなら、何も付けないのと同じなので引数を増やさない
                if network == NetworkClient.defaultNetworkName && options.isEmpty && networks.count == 1 { continue }
                arguments += ["--network", network + options]
            }
        }
        if spec.isNetworkEnabled {
            arguments += spec.dnsSearchDomains.flatMap { ["--dns-search", $0] }
        }
        arguments += spec.ports.flatMap { ["--publish", $0] }
        arguments += spec.labels.sorted { $0.key < $1.key }.flatMap { ["--label", "\($0.key)=\($0.value)"] }
        arguments += spec.volumes.flatMap { ["--volume", volumeArgument(for: $0)] }
        return arguments
    }

    static func volumeArgument(for mount: VolumeMount) -> String {
        let mode = mount.isReadOnly ? ":ro" : ""
        switch mount.source {
        case .hostPath(let path): return "\(path):\(mount.target)\(mode)"
        case .named(let name): return "\(name):\(mount.target)\(mode)"
        case .anonymous: return mount.target
        }
    }
}

extension RuntimeKit.ContainerStatus {
    init(_ status: RuntimeStatus) {
        switch status {
        case .running: self = .running
        case .stopped: self = .stopped
        case .stopping: self = .stopping
        case .unknown: self = .unknown
        }
    }
}

enum XPCRuntimeError: Error {
    case emptyCommand
    case processWaitEnded
    case processDidNotExitAfterKill
}

private actor TimeoutState {
    private(set) var isTimedOut = false

    func markTimedOut() {
        isTimedOut = true
    }
}
