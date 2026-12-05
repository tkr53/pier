import Foundation
import MCP
import PierCore
import RuntimeKit

extension PierToolbox {
    private static let secondsPerMinute = 60
    private static let ttlMinutesRange = 1...Int(SandboxManager.maxTTL.components.seconds) / secondsPerMinute

    func callSandboxTool(name: String, arguments: ToolArguments) async throws -> CallTool.Result {
        await reapExpiredSandboxes()
        switch name {
        case SandboxToolCatalog.create:
            // 分を秒に直す掛け算があふれないよう、先に許される範囲へ丸める
            let ttl = arguments.int("ttl_minutes").map { minutes in
                Duration.seconds(minutes.clamped(to: Self.ttlMinutesRange) * Self.secondsPerMinute)
            } ?? SandboxManager.defaultTTL
            let image = arguments.string("image") ?? SandboxManager.defaultImage
            let isNetworkEnabled = arguments.bool("network") ?? false
            // ネットワークはサンドボックスから外へ情報を持ち出せる唯一の経路なので、人の承認を挟む
            if isNetworkEnabled {
                try await requireApproval(ApprovalRequest(
                    kind: .networkSandbox,
                    title: "Create a sandbox with network access",
                    detail: image
                ))
            }
            let sandbox = try await sandboxes.create(image: image, isNetworkEnabled: isNetworkEnabled, ttl: ttl)
            let info = SandboxOutput(sandbox)
            let expiry = info.expiresAt.map { ", destroyed automatically at \($0)" } ?? ""
            return try structuredResult(info, summary: "Created \(info.id) (\(info.image), network \(info.network ? "on" : "off")\(expiry)).")

        case SandboxToolCatalog.list:
            let list = SandboxListOutput(sandboxes: try await sandboxes.list().map(SandboxOutput.init))
            let summary = list.sandboxes.isEmpty
                ? "No sandboxes."
                : list.sandboxes.map { "\($0.id)\t\($0.status)\tnetwork \($0.network ? "on" : "off")\t\($0.image)" }.joined(separator: "\n")
            return try structuredResult(list, summary: summary)

        case SandboxToolCatalog.exec:
            let timeoutSeconds = arguments.int("timeout_seconds").map { Duration.seconds($0) } ?? SandboxManager.defaultExecTimeout
            let result = try await sandboxes.exec(
                id: try arguments.requiredString("id"),
                command: try arguments.requiredStringArray("command"),
                timeout: timeoutSeconds
            )
            let output = ExecOutput(result)
            return try structuredResult(output, summary: output.summary)

        case SandboxToolCatalog.writeFile:
            let path = try arguments.requiredString("path")
            let content = try arguments.requiredString("content", allowEmpty: true)
            try await sandboxes.writeFile(id: try arguments.requiredString("id"), path: path, contents: Data(content.utf8))
            return textResult("Wrote \(content.utf8.count) bytes to \(path).")

        case SandboxToolCatalog.readFile:
            let path = try arguments.requiredString("path")
            let data = try await sandboxes.readFile(id: try arguments.requiredString("id"), path: path)
            guard let text = String(data: data, encoding: .utf8) else {
                throw ToolFailure("\(path) is not UTF-8 text. Use sandbox_exec with base64 or xxd to inspect binary files.")
            }
            return textResult(text)

        case SandboxToolCatalog.destroy:
            let id = try arguments.requiredString("id")
            try await sandboxes.destroy(id: id)
            return textResult("Destroyed \(id).")

        default:
            throw ToolFailure("Unknown sandbox tool \"\(name)\".")
        }
    }

    /// エージェントの頼んだ操作とは別の後片付けなので、失敗しても操作は続け、理由は stderr に残す（stdout は JSON-RPC 専用）。
    private func reapExpiredSandboxes() async {
        do {
            try await sandboxes.reapExpired()
        } catch {
            FileHandle.standardError.write(Data("pier: failed to destroy expired sandboxes: \(error)\n".utf8))
        }
    }
}

struct SandboxOutput: Codable {
    let id: String
    let image: String
    let status: String
    let network: Bool
    let expiresAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, image, status, network
        case expiresAt = "expires_at"
    }

    init(_ sandbox: SandboxInfo) {
        id = sandbox.id
        image = sandbox.image
        status = sandbox.status.rawValue
        network = sandbox.isNetworkEnabled
        expiresAt = sandbox.expiresAt?.formatted(.iso8601)
    }
}

struct SandboxListOutput: Codable {
    let sandboxes: [SandboxOutput]
}

struct ExecOutput: Codable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
    let truncated: Bool

    private enum CodingKeys: String, CodingKey {
        case exitCode = "exit_code", stdout, stderr, timedOut = "timed_out", truncated
    }

    init(_ result: ExecResult) {
        exitCode = result.exitCode
        stdout = result.stdout
        stderr = result.stderr
        timedOut = result.isTimedOut
        truncated = result.isTruncated
    }

    var summary: String {
        var lines = [timedOut ? "Timed out and was killed (exit code \(exitCode))." : "Finished with exit code \(exitCode)."]
        if truncated { lines.append("Output was truncated at 64 KiB per stream.") }
        if !stdout.isEmpty { lines.append("--- stdout\n\(stdout)") }
        if !stderr.isEmpty { lines.append("--- stderr\n\(stderr)") }
        return lines.joined(separator: "\n")
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
