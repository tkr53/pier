import MCP

enum SandboxToolCatalog {
    static let create = "sandbox_create"
    static let list = "sandbox_list"
    static let exec = "sandbox_exec"
    static let writeFile = "sandbox_write_file"
    static let readFile = "sandbox_read_file"
    static let destroy = "sandbox_destroy"

    static let names: Set<String> = [create, list, exec, writeFile, readFile, destroy]

    private static let idProperty: Value = .object([
        "type": "string",
        "description": "Sandbox ID returned by sandbox_create, e.g. sandbox-1a2b3c4d.",
    ])
    private static let pathProperty: Value = .object([
        "type": "string",
        "description": "Absolute path inside the sandbox, e.g. /work/main.py.",
    ])

    static let all: [Tool] = [
        Tool(
            name: create,
            description: """
            Create a disposable Linux sandbox. Each sandbox is its own lightweight VM, isolated from this Mac and \
            from other containers. Networking is OFF unless network is true; enable it only when the task needs to \
            download packages. Destroy the sandbox with sandbox_destroy when finished; otherwise it is destroyed \
            automatically after ttl_minutes.
            """,
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "image": .object(["type": "string", "description": "OCI image. Defaults to docker.io/library/alpine:latest."]),
                    "network": .object(["type": "boolean", "description": "Allow network access. Defaults to false."]),
                    "ttl_minutes": .object([
                        "type": "integer",
                        "description": "Minutes until the sandbox is destroyed automatically. Defaults to 60; clamped to 1...1440.",
                    ]),
                ]),
            ]),
            annotations: .init(title: "Create sandbox", readOnlyHint: false, destructiveHint: false, idempotentHint: false)
        ),
        Tool(
            name: list,
            description: "List sandboxes created with sandbox_create, with their status and network setting.",
            inputSchema: .object(["type": "object", "properties": .object([:])]),
            annotations: .init(title: "List sandboxes", readOnlyHint: true)
        ),
        Tool(
            name: exec,
            description: """
            Run a command inside a sandbox and wait for it to finish. command is an argv array and is NOT run \
            through a shell; use ["sh", "-c", "..."] for pipes or redirects. A non-zero exit code is reported in the \
            result, not as a tool error. stdout and stderr are each truncated at 64 KiB.
            """,
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "id": idProperty,
                    "command": .object(["type": "array", "items": .object(["type": "string"]), "description": "argv, e.g. [\"python3\", \"/work/main.py\"]."]),
                    "timeout_seconds": .object(["type": "integer", "description": "Kill the command after this many seconds. Defaults to 60, max 600."]),
                ]),
                "required": .array(["id", "command"]),
            ]),
            annotations: .init(title: "Run command in sandbox", readOnlyHint: false, destructiveHint: false, idempotentHint: false)
        ),
        Tool(
            name: writeFile,
            description: "Write a UTF-8 text file inside a sandbox, creating parent directories. Max 1 MiB.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "id": idProperty,
                    "path": pathProperty,
                    "content": .object(["type": "string", "description": "File content."]),
                ]),
                "required": .array(["id", "path", "content"]),
            ]),
            annotations: .init(title: "Write file in sandbox", readOnlyHint: false, destructiveHint: false, idempotentHint: true)
        ),
        Tool(
            name: readFile,
            description: "Read a UTF-8 text file from a sandbox. Reads at most 1 MiB.",
            inputSchema: .object([
                "type": "object",
                "properties": .object(["id": idProperty, "path": pathProperty]),
                "required": .array(["id", "path"]),
            ]),
            annotations: .init(title: "Read file from sandbox", readOnlyHint: true)
        ),
        Tool(
            name: destroy,
            description: "Stop and delete a sandbox. Everything inside it is discarded.",
            inputSchema: .object([
                "type": "object",
                "properties": .object(["id": idProperty]),
                "required": .array(["id"]),
            ]),
            annotations: .init(title: "Destroy sandbox", readOnlyHint: false, destructiveHint: true, idempotentHint: true)
        ),
    ]
}
