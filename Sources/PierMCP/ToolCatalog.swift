import MCP

enum ToolCatalog {
    static let listContainers = "list_containers"
    static let composeUp = "compose_up"
    static let composePs = "compose_ps"
    static let composeDown = "compose_down"
    static let containerLogs = "container_logs"

    private static let projectProperty: Value = .object([
        "type": "string",
        "description": "Compose project name. Containers are named <project>-<service> and labeled with it.",
    ])

    static let all: [Tool] = [
        Tool(
            name: listContainers,
            description: "List every container managed by Apple's container runtime, with its compose project and service if any.",
            inputSchema: .object(["type": "object", "properties": .object([:])]),
            annotations: .init(title: "List containers", readOnlyHint: true)
        ),
        Tool(
            name: composeUp,
            description: """
            Create and start the services of a Docker Compose file in depends_on order. \
            Services that are already running are left untouched, so calling this again is safe. \
            Changing a project that was not created by an agent requires human approval every time. \
            Supported keys: image, ports, environment, depends_on. Provide exactly one of compose_yaml or compose_file.
            """,
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "project": projectProperty,
                    "compose_yaml": .object(["type": "string", "description": "Compose file content."]),
                    "compose_file": .object(["type": "string", "description": "Absolute path to a compose file on this Mac."]),
                ]),
                "required": .array(["project"]),
            ]),
            annotations: .init(title: "Compose up", readOnlyHint: false, destructiveHint: false, idempotentHint: true)
        ),
        Tool(
            name: composePs,
            description: "List the containers of a compose project with their service name and status.",
            inputSchema: .object([
                "type": "object",
                "properties": .object(["project": projectProperty]),
                "required": .array(["project"]),
            ]),
            annotations: .init(title: "Compose ps", readOnlyHint: true)
        ),
        Tool(
            name: composeDown,
            description: "Stop and delete every container of a compose project. Container filesystems are discarded. Requires human approval if the project was not created by an agent.",
            inputSchema: .object([
                "type": "object",
                "properties": .object(["project": projectProperty]),
                "required": .array(["project"]),
            ]),
            annotations: .init(title: "Compose down", readOnlyHint: false, destructiveHint: true, idempotentHint: true)
        ),
        Tool(
            name: containerLogs,
            description: "Return the last lines of a container's stdout/stderr log. Use it to find out why a service failed.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "id": .object(["type": "string", "description": "Container ID, e.g. shop-web."]),
                    "tail": .object(["type": "integer", "description": "Number of lines from the end. Defaults to 100."]),
                ]),
                "required": .array(["id"]),
            ]),
            annotations: .init(title: "Container logs", readOnlyHint: true)
        ),
    ]
}
