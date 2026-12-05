import Foundation
import Testing
@testable import RuntimeKit

@Suite("LogTailReader")
struct LogTailReaderTests {
    private func makeLogFile(_ content: String) throws -> FileHandle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pier-log-\(UUID().uuidString).log")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return try FileHandle(forReadingFrom: url)
    }

    @Test("末尾から指定行数を古い順で返す")
    func readsLastLines() throws {
        let handle = try makeLogFile((1...10).map { "line \($0)" }.joined(separator: "\n") + "\n")

        #expect(try LogTailReader.lastLines(of: handle, count: 3) == ["line 8", "line 9", "line 10"])
    }

    @Test("チャンクの境界をまたぐ行も欠けずに返す")
    func readsLinesAcrossChunkBoundary() throws {
        let longLine = String(repeating: "x", count: 50)
        let handle = try makeLogFile("first\n\(longLine)\nlast")

        #expect(try LogTailReader.lastLines(of: handle, count: 2, chunkSize: 16) == [longLine, "last"])
    }

    @Test("読み込むバイト数に上限を設け、ファイル全体を読まない")
    func stopsAtByteLimit() throws {
        let handle = try makeLogFile((1...1000).map { "line \($0)" }.joined(separator: "\n"))

        let lines = try LogTailReader.lastLines(of: handle, count: 1000, chunkSize: 64, maxBytes: 128)

        #expect(lines.last == "line 1000")
        #expect(lines.count < 20)
    }
}
