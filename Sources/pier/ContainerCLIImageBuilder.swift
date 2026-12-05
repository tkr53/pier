import Foundation
import PierCore

/// apple/container のビルドは BuildKit のビルダーコンテナと gRPC で話すため XPC の API がなく、公式 CLI に任せる。
struct ContainerCLIImageBuilder: ImageBuilder {
    private static let searchDirectories = ["/usr/local/bin", "/opt/homebrew/bin"]

    struct BuildFailed: Error, CustomStringConvertible {
        let tag: String
        let exitCode: Int32
        var description: String { "\(tag) のビルドに失敗しました（container build の終了コード \(exitCode)）" }
    }

    struct ContainerCLINotFound: Error, CustomStringConvertible {
        var description: String { "container コマンドが見つかりません。apple/container をインストールしてください" }
    }

    func build(context: String, dockerfile: String?, tag: String) async throws {
        var arguments = ["build", "--tag", tag]
        if let dockerfile {
            // container build の -f はカレントディレクトリ基準なので、Compose と同じく context 基準の絶対パスにする
            let path = dockerfile.hasPrefix("/") ? dockerfile : URL(fileURLWithPath: context).appendingPathComponent(dockerfile).path
            arguments += ["--file", path]
        }
        arguments.append(context)

        let process = Process()
        process.executableURL = try Self.locateContainerCLI()
        process.arguments = arguments
        let exitCode = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard exitCode == 0 else { throw BuildFailed(tag: tag, exitCode: exitCode) }
    }

    private static func locateContainerCLI() throws -> URL {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for directory in searchDirectories + pathDirectories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("container")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        throw ContainerCLINotFound()
    }
}
