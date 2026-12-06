import Foundation
import ComposeKit
import PierCore
import PierLocalization

/// apple/container のビルドは BuildKit のビルダーコンテナと gRPC で話すため XPC の API がなく、公式 CLI に任せる。
struct ContainerCLIImageBuilder: ImageBuilder {
    private static let searchDirectories = ["/usr/local/bin", "/opt/homebrew/bin"]

    struct BuildFailed: Error, CustomStringConvertible {
        let tag: String
        let exitCode: Int32
        var description: String { String(localized: "Failed to build \(tag) (container build exited with code \(Int(exitCode)))", bundle: .pierLocalized) }
    }

    struct ContainerCLINotFound: Error, CustomStringConvertible {
        var description: String { String(localized: "The container command was not found. Install apple/container.", bundle: .pierLocalized) }
    }

    func build(_ build: ComposeBuild, tag: String) async throws {
        let context = build.context
        var arguments = ["build", "--tag", tag]
        if let target = build.target {
            arguments += ["--target", target]
        }
        if let dockerfile = build.dockerfile {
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
