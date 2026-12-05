import Yams

public enum ComposeParser {
    public static func parse(_ yaml: String) throws -> ComposeProject {
        try YAMLDecoder().decode(ComposeProject.self, from: yaml)
    }
}

public struct ComposeProject: Sendable, Equatable, Decodable {
    public var services: [String: ComposeService]

    public init(services: [String: ComposeService]) {
        self.services = services
    }
}

public struct ComposeService: Sendable, Equatable, Decodable {
    public var image: String?
    public var ports: [String] = []
    public var environment: [String: String] = [:]
    public var dependsOn: Set<String> = []
    /// nil ならイメージの既定コマンドを使う。
    public var command: [String]?
    public var volumes: [ComposeVolume] = []

    public init(
        image: String? = nil,
        ports: [String] = [],
        environment: [String: String] = [:],
        dependsOn: Set<String> = []
    ) {
        self.image = image
        self.ports = ports
        self.environment = environment
        self.dependsOn = dependsOn
    }

    private enum CodingKeys: String, CodingKey {
        case image, ports, environment, command, volumes
        case dependsOn = "depends_on"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        ports = try container.decodeIfPresent([String].self, forKey: .ports) ?? []
        environment = try container.decodeIfPresent(KeyValueList.self, forKey: .environment)?.values ?? [:]
        dependsOn = try container.decodeIfPresent(DependencyList.self, forKey: .dependsOn)?.names ?? []
        command = try container.decodeIfPresent(CommandValue.self, forKey: .command)?.arguments
        volumes = try container.decodeIfPresent([ComposeVolume].self, forKey: .volumes) ?? []
    }
}

/// Compose 仕様では `command` にリストと文字列の両方が許される。
struct CommandValue: Decodable {
    let arguments: [String]

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
            arguments = list
            return
        }
        arguments = try ShellWords.split(container.decode(String.self))
    }
}

/// `- db` のリストと `db: { condition: ... }` のマップの両方を受け付ける。conditionは現状未対応のため名前だけ取り出す。
struct DependencyList: Decodable {
    let names: Set<String>

    private struct Condition: Decodable {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
            names = Set(list)
            return
        }
        names = Set(try container.decode([String: Condition].self).keys)
    }
}

/// Compose仕様では `KEY: value` のマップと `- KEY=value` のリストの両方が許されるため、どちらも受け付ける。
struct KeyValueList: Decodable {
    let values: [String: String]

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let map = try? container.decode([String: String].self) {
            values = map
            return
        }
        let entries = try container.decode([String].self)
        values = Dictionary(
            try entries.map { entry in
                let separatorIndex = entry.firstIndex(of: "=") ?? entry.endIndex
                let key = String(entry[..<separatorIndex])
                guard !key.isEmpty else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "environment entry \"\(entry)\" has no variable name; use KEY=value"
                    )
                }
                let value = separatorIndex < entry.endIndex ? String(entry[entry.index(after: separatorIndex)...]) : ""
                return (key, value)
            },
            uniquingKeysWith: { _, last in last }
        )
    }
}
