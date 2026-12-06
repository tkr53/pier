import Darwin
import Foundation
import Testing
@testable import RuntimeXPC

@Suite("ProcessOutputCollector")
struct ProcessOutputCollectorTests {
    @Test("閉じたファイル記述子から読んでも例外で落とさず、読み終わりとして扱う")
    func readingClosedDescriptorDoesNotCrash() throws {
        let pipe = Pipe()
        let descriptor = dup(pipe.fileHandleForReading.fileDescriptor)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        close(descriptor)

        #expect(ProcessOutputCollector.readChunk(from: handle) == nil)
    }

    @Test("書き込み側を閉じるまでの出力を集め、上限を超えた分は切り詰める")
    func collectsOutputUpToLimit() async throws {
        let pipe = Pipe()
        let collector = ProcessOutputCollector(handle: pipe.fileHandleForReading, limit: 5)
        pipe.fileHandleForWriting.write(Data("hello world".utf8))
        try pipe.fileHandleForWriting.close()

        let deadline = ContinuousClock.now + .seconds(5)
        while !collector.isFinished, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let output = collector.finish()

        #expect(output.data == Data("hello".utf8))
        #expect(output.isTruncated)
    }
}
