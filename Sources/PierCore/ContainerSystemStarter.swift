import Foundation

/// apple/container の apiserver が止まっていれば起動する。
/// 起動処理は container CLI が自分の置き場所から apiserver の場所を求めて launchd に登録するため、ライブラリからは呼べず CLI を実行する。
public struct ContainerSystemStarter: Sendable {
    public struct CommandResult: Sendable {
        public var exitCode: Int32
        public var output: String

        public init(exitCode: Int32, output: String) {
            self.exitCode = exitCode
            self.output = output
        }
    }

    public enum Outcome: Equatable, Sendable {
        case alreadyRunning
        case started
    }

    public enum StartError: Error, Equatable {
        case notInstalled
        case failed(output: String)
    }

    /// GUI アプリの PATH には /usr/local/bin が入らないため、公式インストーラーの置き場所を直接探す。
    private static let candidatePaths = ["/usr/local/bin/container", "/opt/homebrew/bin/container"]

    private let executable: URL?
    private let run: @Sendable (URL, [String]) async throws -> CommandResult

    public init(
        executable: URL? = Self.installedExecutable(),
        run: @escaping @Sendable (URL, [String]) async throws -> CommandResult = Self.runCommand
    ) {
        self.executable = executable
        self.run = run
    }

    public func startIfNeeded() async throws -> Outcome {
        guard let executable else { throw StartError.notInstalled }
        if try await run(executable, ["system", "status"]).exitCode == 0 { return .alreadyRunning }
        // カーネルが未導入だと入れるか対話で尋ねるが、GUI からは答えられず止まってしまうため尋ねさせない
        let result = try await run(executable, ["system", "start", "--disable-kernel-install"])
        guard result.exitCode == 0 else { throw StartError.failed(output: result.output) }
        return .started
    }

    public static func installedExecutable() -> URL? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func runCommand(_ executable: URL, _ arguments: [String]) async throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // 出力がパイプの容量を超えると相手が書き込みで止まり終了しないため、終了を待つのと並行して読む
        let reader = pipe.fileHandleForReading
        let output = Task.detached { String(decoding: reader.readDataToEndOfFile(), as: UTF8.self) }
        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                // 起動できなかったときは誰も書き込み側を閉じず、読み取りが EOF を待ち続けるため閉じておく
                do {
                    try pipe.fileHandleForWriting.close()
                } catch let closeError {
                    FileHandle.standardError.write(Data("pier: failed to close the output pipe: \(closeError)\n".utf8))
                }
                continuation.resume(throwing: error)
            }
        }
        return CommandResult(exitCode: exitCode, output: await output.value)
    }
}
