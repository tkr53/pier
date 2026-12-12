import Yams

/// `service` が nil ならトップレベルのキー。
public struct IgnoredComposeKey: Sendable, Equatable {
    public var service: String?
    public var key: String

    public init(service: String?, key: String) {
        self.service = service
        self.key = key
    }
}

extension ComposeParser {
    /// 名前付きボリュームは宣言がなくても作られ、version は Compose 自身も読まないので、書いてあっても動きは変わらない。
    static let harmlessTopLevelKeys: Set<String> = ["version", "volumes"]
    static let supportedTopLevelKeys = Set(ComposeProject.CodingKeys.allCases.map(\.rawValue)).union(harmlessTopLevelKeys)
    static let supportedServiceKeys = Set(ComposeService.CodingKeys.allCases.map(\.rawValue))

    /// Decodable は読み飛ばしたキーを教えないので、ノードを直接たどる。型の誤りがあっても調べられるよう、デコードはしない。
    public static func ignoredKeys(in yaml: String) throws -> [IgnoredComposeKey] {
        guard case .mapping(let root)? = try Yams.compose(yaml: yaml) else { return [] }
        var ignored: [IgnoredComposeKey] = []
        for (keyNode, value) in root {
            guard let key = keyNode.string else { continue }
            if !supportedTopLevelKeys.contains(key) {
                ignored.append(IgnoredComposeKey(service: nil, key: key))
            }
            guard key == "services", case .mapping(let services) = value else { continue }
            for (serviceNode, serviceValue) in services {
                guard let service = serviceNode.string, case .mapping(let options) = serviceValue else { continue }
                for option in options.keys.compactMap(\.string) where !supportedServiceKeys.contains(option) {
                    ignored.append(IgnoredComposeKey(service: service, key: option))
                }
            }
        }
        return ignored
    }
}
