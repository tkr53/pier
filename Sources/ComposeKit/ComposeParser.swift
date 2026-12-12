import Yams

public enum ComposeParser {
    /// `environment` は `${VAR}` の展開に使う。既定の空にすると既定値の書式だけが効き、ホストの環境変数は入らない。
    public static func parse(_ yaml: String, environment: [String: String] = [:]) throws -> ComposeProject {
        guard let node = try Yams.compose(yaml: yaml) else {
            return try YAMLDecoder().decode(ComposeProject.self, from: yaml)
        }
        // 解析前の文字列に展開すると、値に含まれる改行や ":" でファイルの構造を書き換えられるため、解析後の値だけを展開する
        return try YAMLDecoder().decode(ComposeProject.self, from: interpolated(node, environment: environment))
    }

    private static func interpolated(_ node: Node, environment: [String: String]) throws -> Node {
        switch node {
        case .scalar(var scalar):
            guard scalar.string.contains("$") else { return node }
            scalar.string = try ComposeInterpolation.interpolate(scalar.string, environment: environment)
            return .scalar(scalar)
        case .mapping(let mapping):
            let pairs = try mapping.map { ($0.key, try interpolated($0.value, environment: environment)) }
            return .mapping(Node.Mapping(pairs, mapping.tag, mapping.style, mapping.mark))
        case .sequence(let sequence):
            let nodes = try sequence.map { try interpolated($0, environment: environment) }
            return .sequence(Node.Sequence(nodes, sequence.tag, sequence.style, sequence.mark))
        case .alias:
            return node
        }
    }
}

public struct ComposeProject: Sendable, Equatable, Decodable {
    public var services: [String: ComposeService]
    public var networks: [String: ComposeNetwork]

    public init(services: [String: ComposeService], networks: [String: ComposeNetwork] = [:]) {
        self.services = services
        self.networks = networks
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case services, networks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        services = try container.decode([String: ComposeService].self, forKey: .services)
        // 値なし（`front:`）は null になるため Optional で受ける
        let rawNetworks = try container.decodeIfPresent([String: RawComposeNetwork?].self, forKey: .networks) ?? [:]
        networks = Dictionary(uniqueKeysWithValues: rawNetworks.map { key, raw in
            (key, (raw ?? RawComposeNetwork()).resolved(key: key))
        })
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
    /// depends_on のうち `condition: service_healthy` が付いたもの。
    public var healthyDependencies: Set<String> = []
    /// depends_on のうち `condition: service_completed_successfully` が付いたもの。
    public var completedDependencies: Set<String> = []
    public var healthcheck: ComposeHealthcheck?
    public var build: ComposeBuild?
    public var restart: ComposeRestartPolicy = .no
    /// 空なら apple/container 組み込みの default ネットワークにつなぐ。
    public var networks: [ServiceNetwork] = []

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

    enum CodingKeys: String, CodingKey, CaseIterable {
        case image, ports, environment, command, volumes, healthcheck, build, restart, networks
        case dependsOn = "depends_on"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        ports = try container.decodeIfPresent([String].self, forKey: .ports) ?? []
        environment = try container.decodeIfPresent(KeyValueList.self, forKey: .environment)?.values ?? [:]
        let dependencies = try container.decodeIfPresent(DependencyList.self, forKey: .dependsOn)
        dependsOn = dependencies?.names ?? []
        healthyDependencies = dependencies?.healthyNames ?? []
        completedDependencies = dependencies?.completedNames ?? []
        healthcheck = try container.decodeIfPresent(HealthcheckValue.self, forKey: .healthcheck)?.healthcheck
        build = try container.decodeIfPresent(ComposeBuild.self, forKey: .build)
        command = try container.decodeIfPresent(CommandValue.self, forKey: .command)?.arguments
        volumes = try container.decodeIfPresent([ComposeVolume].self, forKey: .volumes) ?? []
        restart = try container.decodeIfPresent(String.self, forKey: .restart).map(ComposeRestartPolicy.init(parsing:)) ?? .no
        networks = try container.decodeIfPresent(ServiceNetworkList.self, forKey: .networks)?.networks ?? []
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

/// `- db` のリストと `db: { condition: ... }` のマップの両方を受け付ける。
struct DependencyList: Decodable {
    let names: Set<String>
    let healthyNames: Set<String>
    let completedNames: Set<String>

    private static let supportedConditions: Set<String> = ["service_started", "service_healthy", "service_completed_successfully"]

    private struct Dependency: Decodable {
        var condition: String?
    }

    struct UnsupportedCondition: Error, CustomStringConvertible {
        let condition: String
        var description: String { "depends_on condition \"\(condition)\" is not supported (use service_started, service_healthy, or service_completed_successfully)" }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
            names = Set(list)
            healthyNames = []
            completedNames = []
            return
        }
        let map = try container.decode([String: Dependency].self)
        for condition in map.values.compactMap(\.condition) where !Self.supportedConditions.contains(condition) {
            throw UnsupportedCondition(condition: condition)
        }
        names = Set(map.keys)
        healthyNames = Set(map.filter { $0.value.condition == "service_healthy" }.keys)
        completedNames = Set(map.filter { $0.value.condition == "service_completed_successfully" }.keys)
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
