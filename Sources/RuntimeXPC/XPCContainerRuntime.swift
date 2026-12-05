import ArgumentParser
import Foundation
import ContainerAPIClient
import ContainerResource
import Logging
import RuntimeKit

/// apple/containerのデーモンとXPCで直接通信する実装。
/// 設定の組み立ては本家CLIの `container run` と同じ `Utility.containerConfigFromFlags` に委ね、ポートやラベルの解釈を本家と一致させる。
public struct XPCContainerRuntime: ContainerRuntime {
    private let client = ContainerClient()
    private let log = Logger(label: "pier.runtime.xpc")

    public init() {}

    public func list() async throws -> [ContainerSummary] {
        try await client.list().map { snapshot in
            ContainerSummary(
                id: snapshot.id,
                image: snapshot.configuration.image.reference,
                status: RuntimeKit.ContainerStatus(snapshot.status),
                labels: snapshot.configuration.labels
            )
        }
    }

    public func create(_ spec: ContainerSpec) async throws {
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
        try await client.create(configuration: configuration, kernel: kernel, initImage: initImage)
    }

    public func start(id: String) async throws {
        let io = try ProcessIO.create(tty: false, interactive: false, detach: true)
        defer { try? io.close() }
        let process = try await client.bootstrap(id: id, stdio: io.stdio)
        try await process.start()
        try io.closeAfterStart()
    }

    public func stop(id: String) async throws {
        try await client.stop(id: id)
    }

    public func delete(id: String) async throws {
        try await client.delete(id: id)
    }

    public func logs(id: String, tailLines: Int) async throws -> [String] {
        // logs(id:) は [コンテナのstdio, ブートログ] を返す
        guard let stdioLog = try await client.logs(id: id).first else { return [] }
        defer { try? stdioLog.close() }
        return try LogTailReader.lastLines(of: stdioLog, count: tailLines)
    }

    public func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult {
        let snapshot = try await client.get(id: id)
        guard snapshot.status == .running else { throw ContainerRuntimeError.notRunning(id: id) }
        guard let executable = command.first else { throw XPCRuntimeError.emptyCommand }

        var configuration = snapshot.configuration.initProcess
        configuration.executable = executable
        configuration.arguments = Array(command.dropFirst())
        configuration.terminal = false

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdout = ProcessOutputCollector(handle: stdoutPipe.fileHandleForReading, limit: Self.maxExecOutputBytes)
        let stderr = ProcessOutputCollector(handle: stderrPipe.fileHandleForReading, limit: Self.maxExecOutputBytes)
        let process = try await client.createProcess(
            containerId: id,
            processId: UUID().uuidString.lowercased(),
            configuration: configuration,
            stdio: [nil, stdoutPipe.fileHandleForWriting, stderrPipe.fileHandleForWriting]
        )
        try await process.start()
        // 書き込み側はXPCでデーモンに渡し済み。手元の複製を閉じないとEOFが届かない
        try stdoutPipe.fileHandleForWriting.close()
        try stderrPipe.fileHandleForWriting.close()

        let (exitCode, isTimedOut) = try await Self.waitForExit(of: process, timeout: timeout)
        await Self.waitForOutputDrain([stdout, stderr])
        let collectedStdout = stdout.finish()
        let collectedStderr = stderr.finish()
        return ExecResult(
            exitCode: exitCode,
            stdout: collectedStdout.text,
            stderr: collectedStderr.text,
            isTimedOut: isTimedOut,
            isTruncated: collectedStdout.isTruncated || collectedStderr.isTruncated
        )
    }

    public func writeFile(id: String, path: String, contents: Data) async throws {
        let temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString)")
        try contents.write(to: temporaryURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try await client.copyIn(id: id, source: temporaryURL.path, destination: path, createParents: true)
    }

    public func readFile(id: String, path: String, maxBytes: Int) async throws -> Data {
        let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("pier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let destination = temporaryDirectory.appendingPathComponent("file")
        do {
            try await client.copyOut(id: id, source: path, destination: destination.path)
        } catch {
            throw ContainerRuntimeError.fileNotFound(id: id, path: path)
        }
        let handle = try FileHandle(forReadingFrom: destination)
        defer { try? handle.close() }
        return try handle.read(upToCount: maxBytes) ?? Data()
    }

    private static let maxExecOutputBytes = 64 * 1024
    /// プロセス終了後、パイプに残った出力を読み切るまで待つ上限
    private static let outputDrainGracePeriod: Duration = .seconds(2)
    private static let outputDrainPollInterval: Duration = .milliseconds(20)

    private static func waitForExit(of process: any ClientProcess, timeout: Duration) async throws -> (Int32, Bool) {
        try await withThrowingTaskGroup(of: Int32?.self) { group in
            group.addTask { try await process.wait() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            var isTimedOut = false
            while let next = try await group.next() {
                if let exitCode = next {
                    group.cancelAll()
                    return (exitCode, isTimedOut)
                }
                isTimedOut = true
                try? await process.kill(SIGKILL)
            }
            throw XPCRuntimeError.processWaitEnded
        }
    }

    private static func waitForOutputDrain(_ collectors: [ProcessOutputCollector]) async {
        let deadline = ContinuousClock.now + outputDrainGracePeriod
        while ContinuousClock.now < deadline, !collectors.allSatisfy(\.isFinished) {
            try? await Task.sleep(for: outputDrainPollInterval)
        }
    }

    static func processArguments(for spec: ContainerSpec) -> [String] {
        spec.environment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
    }

    static func managementArguments(for spec: ContainerSpec) -> [String] {
        ["--name", spec.id]
            + (spec.entrypoint.map { ["--entrypoint", $0] } ?? [])
            + (spec.isNetworkEnabled ? [] : ["--network", NetworkClient.noNetworkName])
            + spec.ports.flatMap { ["--publish", $0] }
            + spec.labels.sorted { $0.key < $1.key }.flatMap { ["--label", "\($0.key)=\($0.value)"] }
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
}
