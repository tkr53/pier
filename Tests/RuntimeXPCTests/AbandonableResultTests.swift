import Foundation
import Testing
@testable import RuntimeXPC

@Suite("AbandonableResult")
struct AbandonableResultTests {
    @Test("処理が終われば結果を返し、待ち始める前に終わっていても返す")
    func returnsResult() async throws {
        let result = AbandonableResult { 7 }

        #expect(try await result.value() == 7)
        #expect(try await result.value() == 7)
    }

    @Test("処理の失敗はそのまま投げる")
    func rethrowsFailure() async {
        struct Failed: Error {}
        let result = AbandonableResult<Int> { throw Failed() }

        await #expect(throws: Failed.self) { try await result.value() }
    }

    @Test("キャンセルに応じない処理でも、待つ側はキャンセルされたらすぐ抜ける", .timeLimit(.minutes(1)))
    func abandonsOnCancellation() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let result = AbandonableResult<Int> {
            // キャンセルを無視して返事を待ち続ける XPC 呼び出しの代わり
            for await _ in gate.stream {}
            return 1
        }
        let waiting = Task { try await result.value() }

        waiting.cancel()

        await #expect(throws: CancellationError.self) { try await waiting.value }
        gate.continuation.finish()
    }
}
