import Foundation
import MCP
import PierCore
import RuntimeKit

extension PierToolbox {
    func callSandboxTool(name: String, arguments: ToolArguments) async throws -> CallTool.Result {
        switch name {
        case SandboxToolCatalog.create:
            let sandbox = try await sandboxes.create(
                image: arguments.string("image") ?? SandboxManager.defaultImage,
                isNetworkEnabled: arguments.bool("network") ?? false
            )
            let info = SandboxOutput(sandbox)
            return try structuredResult(info, summary: "Created \(info.id) (\(info.image), network \(info.network ? "on" : "off")).")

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
}

struct SandboxOutput: Codable {
    let id: String
    let image: String
    let status: String
    let network: Bool

    init(_ sandbox: SandboxInfo) {
        id = sandbox.id
        image = sandbox.image
        status = sandbox.status.rawValue
        network = sandbox.isNetworkEnabled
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
