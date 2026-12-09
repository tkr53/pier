/// /etc/hosts のうち Pier が書いた部分だけを目印で囲み、イメージ由来の行には触れずに入れ替える。
enum HostsFile {
    static let beginMarker = "# BEGIN pier compose"
    static let endMarker = "# END pier compose"
    private static let localhostLine = "127.0.0.1 localhost"

    /// 1 行分。names の先頭がサービス名で、残りは別名。
    struct Entry: Equatable {
        var names: [String]
        var address: String
    }

    /// 並びを固定して、内容が同じなら書き込みを省けるようにする。
    static func merging(_ existing: String, entries: [Entry]) -> String {
        var kept: [Substring] = []
        var isInsidePierBlock = false
        for line in existing.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == beginMarker { isInsidePierBlock = true; continue }
            if line == endMarker { isInsidePierBlock = false; continue }
            if !isInsidePierBlock { kept.append(line) }
        }
        while kept.last?.isEmpty == true { kept.removeLast() }

        // 元の内容を読めずに空で上書きすると localhost まで消え、localhost 宛てのヘルスチェックが失敗し続けるため補う
        let hasLocalhost = kept.contains { line in
            !line.hasPrefix("#") && line.split(whereSeparator: \.isWhitespace).dropFirst().contains("localhost")
        }
        let localhostEntry = hasLocalhost ? [] : [localhostLine]
        let block = [beginMarker] + localhostEntry + entries.map { "\($0.address) \($0.names.joined(separator: " "))" } + [endMarker]
        return (kept.map(String.init) + block).joined(separator: "\n") + "\n"
    }
}
