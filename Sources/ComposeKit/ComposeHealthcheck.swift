public struct ComposeHealthcheck: Sendable, Equatable {
    public static let defaultInterval = Duration.seconds(30)
    public static let defaultTimeout = Duration.seconds(30)
    public static let defaultRetries = 3
    public static let maxRetries = 100

    /// コンテナ内で実行する引数列。CMD-SHELL と文字列形式は /bin/sh -c に包んである。
    public var command: [String]
    public var interval: Duration
    public var timeout: Duration
    public var retries: Int
    /// この間の失敗は回数に数えない（起動に時間のかかるサービスのため）。
    public var startPeriod: Duration

    public init(
        command: [String],
        interval: Duration = defaultInterval,
        timeout: Duration = defaultTimeout,
        retries: Int = defaultRetries,
        startPeriod: Duration = .zero
    ) {
        self.command = command
        self.interval = interval
        self.timeout = timeout
        self.retries = retries
        self.startPeriod = startPeriod
    }
}

struct InvalidHealthcheck: Error, CustomStringConvertible {
    let description: String
}

/// `healthcheck:` を読み、`test: ["NONE"]` や `disable: true` のときは nil にする。
struct HealthcheckValue: Decodable {
    let healthcheck: ComposeHealthcheck?

    private enum CodingKeys: String, CodingKey {
        case test, interval, timeout, retries, disable
        case startPeriod = "start_period"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isDisabled = try container.decodeIfPresent(Bool.self, forKey: .disable) ?? false
        guard !isDisabled, let command = try Self.command(from: container) else {
            healthcheck = nil
            return
        }
        let retries = try container.decodeIfPresent(Int.self, forKey: .retries) ?? ComposeHealthcheck.defaultRetries
        guard (1...ComposeHealthcheck.maxRetries).contains(retries) else {
            throw InvalidHealthcheck(description: "healthcheck retries must be between 1 and \(ComposeHealthcheck.maxRetries)")
        }
        healthcheck = ComposeHealthcheck(
            command: command,
            interval: try Self.duration(container, .interval) ?? ComposeHealthcheck.defaultInterval,
            timeout: try Self.duration(container, .timeout) ?? ComposeHealthcheck.defaultTimeout,
            retries: retries,
            startPeriod: try Self.duration(container, .startPeriod) ?? .zero
        )
    }

    private static func command(from container: KeyedDecodingContainer<CodingKeys>) throws -> [String]? {
        if let shell = try? container.decode(String.self, forKey: .test) {
            return ["/bin/sh", "-c", shell]
        }
        guard let test = try container.decodeIfPresent([String].self, forKey: .test), let kind = test.first else { return nil }
        let rest = Array(test.dropFirst())
        switch kind {
        case "NONE":
            return nil
        case "CMD" where !rest.isEmpty:
            return rest
        case "CMD-SHELL" where rest.count == 1:
            return ["/bin/sh", "-c", rest[0]]
        default:
            throw InvalidHealthcheck(description: "healthcheck test must start with CMD, CMD-SHELL or NONE")
        }
    }

    private static func duration(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Duration? {
        try container.decodeIfPresent(String.self, forKey: key).map(ComposeDuration.parse)
    }
}

/// Compose の時間の書式（`1m30s`、`500ms` など）。単位のない数値は曖昧なので受け付けない。
enum ComposeDuration {
    private static let microsecondsPerUnit: [String: Int64] = [
        "us": 1, "ms": 1_000, "s": 1_000_000, "m": 60_000_000, "h": 3_600_000_000,
    ]
    /// healthcheck の間隔として意味のある範囲。巨大な値で掛け算があふれてプロセスが落ちるのも防ぐ
    private static let maxMicroseconds: Int64 = 24 * 3_600_000_000

    static func parse(_ text: String) throws -> Duration {
        let invalid = InvalidHealthcheck(description: "\"\(text)\" is not a duration like 30s, 1m30s or 500ms (at most 24h)")
        var totalMicroseconds: Int64 = 0
        var rest = Substring(text)
        guard !rest.isEmpty else { throw invalid }
        while !rest.isEmpty {
            guard let match = rest.prefixMatch(of: #/(\d+)(us|ms|s|m|h)/#),
                  let value = Int64(match.output.1),
                  let unit = microsecondsPerUnit[String(match.output.2)] else { throw invalid }
            let (product, didOverflowMultiplying) = value.multipliedReportingOverflow(by: unit)
            let (sum, didOverflowAdding) = totalMicroseconds.addingReportingOverflow(product)
            guard !didOverflowMultiplying, !didOverflowAdding, sum <= maxMicroseconds else { throw invalid }
            totalMicroseconds = sum
            rest = rest[match.range.upperBound...]
        }
        return .microseconds(totalMicroseconds)
    }
}

public struct ComposeBuild: Sendable, Equatable {
    public var context: String
    public var dockerfile: String?
    /// マルチステージの Dockerfile でビルドするステージ。nil なら最後のステージ。
    public var target: String?

    public init(context: String, dockerfile: String? = nil, target: String? = nil) {
        self.context = context
        self.dockerfile = dockerfile
        self.target = target
    }
}

extension ComposeBuild: Decodable {
    private enum CodingKeys: String, CodingKey {
        case context, dockerfile, target
    }

    public init(from decoder: any Decoder) throws {
        if let context = try? decoder.singleValueContainer().decode(String.self) {
            self.init(context: context)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            context: try container.decodeIfPresent(String.self, forKey: .context) ?? ".",
            dockerfile: try container.decodeIfPresent(String.self, forKey: .dockerfile),
            target: try container.decodeIfPresent(String.self, forKey: .target)
        )
    }
}
