/// Compose の `restart`。apple/container には再起動の仕組みがないため、常駐する Pier のアプリが担う。
public enum ComposeRestartPolicy: Sendable, Equatable {
    case no
    case always
    case unlessStopped
    /// apple/container からは終了コードを得られないため、手動以外で止まったものを失敗とみなす。
    case onFailure(maxRetries: Int?)

    public struct InvalidPolicy: Error, CustomStringConvertible, Equatable {
        public let value: String
        public var description: String { String(localized: "Invalid restart value \"\(value)\" (use no, always, unless-stopped, or on-failure[:count])", bundle: .pierLocalized) }
    }

    public init(parsing raw: String) throws {
        switch raw {
        case "no": self = .no
        case "always": self = .always
        case "unless-stopped": self = .unlessStopped
        case "on-failure": self = .onFailure(maxRetries: nil)
        default:
            let prefix = "on-failure:"
            guard raw.hasPrefix(prefix), let count = Int(raw.dropFirst(prefix.count)), count > 0 else {
                throw InvalidPolicy(value: raw)
            }
            self = .onFailure(maxRetries: count)
        }
    }

    public var labelValue: String {
        switch self {
        case .no: "no"
        case .always: "always"
        case .unlessStopped: "unless-stopped"
        case .onFailure(let maxRetries): maxRetries.map { "on-failure:\($0)" } ?? "on-failure"
        }
    }
}
