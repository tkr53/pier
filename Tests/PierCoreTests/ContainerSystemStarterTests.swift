import Foundation
import Synchronization
import Testing
@testable import PierCore

@Suite("apple/container の起動")
struct ContainerSystemStarterTests {
    final class RecordingRunner: Sendable {
        private let calls = Mutex<[[String]]>([])
        private let exitCodes: [String: Int32]

        init(exitCodes: [String: Int32]) {
            self.exitCodes = exitCodes
        }

        var recorded: [[String]] { calls.withLock { $0 } }

        func run(_ executable: URL, _ arguments: [String]) async throws -> ContainerSystemStarter.CommandResult {
            calls.withLock { $0.append(arguments) }
            return .init(exitCode: exitCodes[arguments.joined(separator: " ")] ?? 0, output: "failed")
        }
    }

    private let executable = URL(fileURLWithPath: "/usr/local/bin/container")

    @Test("動いていれば起動しない")
    func skipsWhenRunning() async throws {
        let runner = RecordingRunner(exitCodes: [:])
        let starter = ContainerSystemStarter(executable: executable, run: runner.run)

        #expect(try await starter.startIfNeeded() == .alreadyRunning)
        #expect(runner.recorded == [["system", "status"]])
    }

    @Test("止まっていれば、カーネルの確認を出さずに起動する")
    func startsWithoutKernelPrompt() async throws {
        let runner = RecordingRunner(exitCodes: ["system status": 1])
        let starter = ContainerSystemStarter(executable: executable, run: runner.run)

        #expect(try await starter.startIfNeeded() == .started)
        #expect(runner.recorded == [["system", "status"], ["system", "start", "--disable-kernel-install"]])
    }

    @Test("起動に失敗したら、出力を添えて失敗として返す")
    func throwsWhenStartFails() async {
        let runner = RecordingRunner(exitCodes: ["system status": 1, "system start --disable-kernel-install": 1])
        let starter = ContainerSystemStarter(executable: executable, run: runner.run)

        await #expect(throws: ContainerSystemStarter.StartError.failed(output: "failed")) {
            try await starter.startIfNeeded()
        }
    }

    @Test("container コマンドが見つからなければ、入っていないとして返す")
    func reportsMissingCommand() async throws {
        let starter = ContainerSystemStarter(executable: nil, run: RecordingRunner(exitCodes: [:]).run)

        await #expect(throws: ContainerSystemStarter.StartError.notInstalled) {
            try await starter.startIfNeeded()
        }
    }
}
