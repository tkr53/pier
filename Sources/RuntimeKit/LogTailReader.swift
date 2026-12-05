import Foundation

/// 長時間動いたコンテナのログは巨大になりうるため、ファイル全体を読まずに末尾から必要な分だけ読む。
public enum LogTailReader {
    private static let newline = UInt8(ascii: "\n")

    public static func lastLines(
        of handle: FileHandle,
        count: Int,
        chunkSize: Int = 4096,
        maxBytes: Int = 1 << 20
    ) throws -> [String] {
        guard count > 0 else { return [] }
        let fileSize = Int(try handle.seekToEnd())
        var offset = fileSize
        var buffer = Data()

        // 求める行数より1つ多く改行が見つかれば、先頭の行も欠けずに切り出せる
        while offset > 0, buffer.count < maxBytes, buffer.filter({ $0 == newline }).count <= count {
            let readSize = min(chunkSize, offset, maxBytes - buffer.count)
            offset -= readSize
            try handle.seek(toOffset: UInt64(offset))
            buffer.insert(contentsOf: handle.readData(ofLength: readSize), at: 0)
        }

        var lines = String(decoding: buffer, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }
        let isReadFromMiddleOfFile = offset > 0
        if isReadFromMiddleOfFile, !lines.isEmpty {
            lines.removeFirst()
        }
        return Array(lines.suffix(count))
    }
}
