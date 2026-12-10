/// トップレベルの `networks:` の 1 項目。
public struct ComposeNetwork: Sendable, Equatable {
    /// true なら外に出られない（apple/container の host-only）。
    public var isInternal: Bool
    /// nil でなければ、Pier は作らずに既存のこの名前のネットワークを使い、down でも消さない。
    public var externalName: String?

    public init(isInternal: Bool = false, externalName: String? = nil) {
        self.isInternal = isInternal
        self.externalName = externalName
    }
}

/// name のない external はキーの名前を使う（Compose 仕様）。キーは呼び出し側しか知らないので、ここでは書いたままを持つ。
struct RawComposeNetwork: Decodable {
    var `internal`: Bool?
    var external: Bool?
    var name: String?

    func resolved(key: String) -> ComposeNetwork {
        ComposeNetwork(isInternal: `internal` ?? false, externalName: external == true ? (name ?? key) : nil)
    }
}

/// サービスの `networks:` の 1 項目。
public struct ServiceNetwork: Sendable, Equatable {
    public var name: String
    /// このネットワークで同じネットワークのサービスから引ける別名。
    public var aliases: [String]

    public init(name: String, aliases: [String] = []) {
        self.name = name
        self.aliases = aliases
    }
}

/// `- front` のリストと `front: { aliases: [...] }` のマップの両方を受け付ける。
struct ServiceNetworkList: Decodable {
    let networks: [ServiceNetwork]

    private struct Options: Decodable {
        var aliases: [String]?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
            networks = list.map { ServiceNetwork(name: $0) }
            return
        }
        // 値なし（`front:`）は null になるため Optional で受ける。辞書の並びは揺れるので名前順に固定する
        let map = try container.decode([String: Options?].self)
        networks = map.sorted { $0.key < $1.key }.map { ServiceNetwork(name: $0.key, aliases: $0.value?.aliases ?? []) }
    }
}
