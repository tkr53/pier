import Foundation

public struct ComposeVolume: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case hostPath(String)
        case named(String)
        /// マウント先だけを書いた `- /scratch`。コンテナごとに使い捨てのボリュームになる。
        case anonymous
    }

    public var source: Source
    public var target: String
    public var isReadOnly: Bool

    public init(source: Source, target: String, isReadOnly: Bool = false) {
        self.source = source
        self.target = target
        self.isReadOnly = isReadOnly
    }

    /// Compose 仕様と同じく、パスらしく書かれたものだけをホストのパスとみなし、それ以外は名前付きボリュームとする。
    static func source(from raw: String) -> Source {
        let isPathLike = raw.hasPrefix("/") || raw.hasPrefix(".") || raw.hasPrefix("~")
        return isPathLike ? .hostPath(raw) : .named(raw)
    }
}

extension ComposeVolume: Decodable {
    struct InvalidVolume: Error, CustomStringConvertible {
        let description: String
    }

    private enum CodingKeys: String, CodingKey {
        case type, source, target
        case readOnly = "read_only"
    }

    public init(from decoder: any Decoder) throws {
        if let short = try? decoder.singleValueContainer().decode(String.self) {
            self = try Self.parseShort(short)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decodeIfPresent(String.self, forKey: .type) ?? "volume"
        let rawSource = try container.decodeIfPresent(String.self, forKey: .source)
        let source: Source
        switch (type, rawSource) {
        case ("bind", let path?): source = .hostPath(path)
        case ("volume", let name?): source = .named(name)
        case ("volume", nil): source = .anonymous
        default:
            throw InvalidVolume(description: "volume type \"\(type)\" is not supported (use bind or volume, with a source for bind)")
        }
        try self.init(
            source: source,
            target: Self.validatedTarget(container.decode(String.self, forKey: .target)),
            isReadOnly: container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        )
    }

    private static func parseShort(_ entry: String) throws -> ComposeVolume {
        let parts = entry.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1:
            return ComposeVolume(source: .anonymous, target: try validatedTarget(parts[0]))
        case 2, 3:
            let mode = parts.count == 3 ? parts[2] : "rw"
            guard mode == "ro" || mode == "rw" else {
                throw InvalidVolume(description: "volume \"\(entry)\" has unsupported mode \"\(mode)\" (use ro or rw)")
            }
            return ComposeVolume(source: source(from: parts[0]), target: try validatedTarget(parts[1]), isReadOnly: mode == "ro")
        default:
            throw InvalidVolume(description: "volume \"\(entry)\" is not SOURCE:TARGET[:MODE]")
        }
    }

    private static func validatedTarget(_ target: String) throws -> String {
        guard target.hasPrefix("/") else {
            throw InvalidVolume(description: "volume target \"\(target)\" must be an absolute path inside the container")
        }
        return target
    }
}

extension ComposeProject {
    /// 相対パスは Compose ファイルの場所が基準。解析時点では場所を知らないので、ファイルを読んだ側で解決する。
    public func resolvingHostPaths(relativeTo directory: URL) -> ComposeProject {
        var resolved = self
        for (name, service) in services {
            resolved.services[name]?.volumes = service.volumes.map { volume in
                guard case .hostPath(let path) = volume.source else { return volume }
                let expanded = (path as NSString).expandingTildeInPath
                let absolute = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : directory.appendingPathComponent(expanded)
                var copy = volume
                copy.source = .hostPath(absolute.standardizedFileURL.path)
                return copy
            }
        }
        return resolved
    }
}
