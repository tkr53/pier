import Yams

public enum ComposeParser {
    public static func parse(_ yaml: String) throws -> ComposeProject {
        try YAMLDecoder().decode(ComposeProject.self, from: yaml)
    }
}

public struct ComposeProject: Sendable, Equatable, Decodable {
    public var services: [String: ComposeService]
}

public struct ComposeService: Sendable, Equatable, Decodable {
    public var image: String?
    public var ports: [String] = []
    public var environment: [String: String] = [:]
    public var dependsOn: Set<String> = []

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
        case image, ports, environment
        case dependsOn = "depends_on"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        ports = try container.decodeIfPresent([String].self, forKey: .ports) ?? []
        environment = try container.decodeIfPresent(KeyValueList.self, forKey: .environment)?.values ?? [:]
        dependsOn = try container.decodeIfPresent(DependencyList.self, forKey: .dependsOn)?.names ?? []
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
            entries.map { entry in
                let parts = entry.split(separator: "=", maxSplits: 1)
                return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
            },
            uniquingKeysWith: { _, last in last }
        )
    }
}
