import Foundation
import Testing
@testable import RuntimeXPC

@Suite("VolumeUsage")
struct VolumeUsageTests {
    @Test("疎なファイルは見かけの大きさではなく、実際にディスクに割り当てた量を返す")
    func reportsAllocatedSizeOfSparseFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "pier-volume-usage-\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: url) }
        let apparentSize: UInt64 = 1 << 30
        let writtenSize = 1 << 20
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data(repeating: 0xAB, count: writtenSize))
        try handle.truncate(atOffset: apparentSize)
        try handle.close()

        let used = try #require(XPCResourceRuntime.usedBytes(ofImageAt: url.path))

        #expect(used >= UInt64(writtenSize))
        #expect(used < apparentSize / 2)
    }

    @Test("ファイルがなければ nil を返す")
    func returnsNilForMissingFile() {
        #expect(XPCResourceRuntime.usedBytes(ofImageAt: "/nonexistent/pier-\(UUID().uuidString)/volume.img") == nil)
    }
}
