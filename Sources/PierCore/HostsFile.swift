/// /etc/hosts のうち Pier が書いた部分だけを目印で囲み、イメージ由来の行には触れずに入れ替える。
enum HostsFile {
    static let beginMarker = "# BEGIN pier compose"
    static let endMarker = "# END pier compose"

    /// entries はサービス名とアドレスの組。並びを固定して、内容が同じなら書き込みを省けるようにする。
    static func merging(_ existing: String, entries: [(service: String, address: String)]) -> String {
        var kept: [Substring] = []
        var isInsidePierBlock = false
        for line in existing.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == beginMarker { isInsidePierBlock = true; continue }
            if line == endMarker { isInsidePierBlock = false; continue }
            if !isInsidePierBlock { kept.append(line) }
        }
        while kept.last?.isEmpty == true { kept.removeLast() }

        let block = [beginMarker] + entries.map { "\($0.address) \($0.service)" } + [endMarker]
        return (kept.map(String.init) + block).joined(separator: "\n") + "\n"
    }
}
