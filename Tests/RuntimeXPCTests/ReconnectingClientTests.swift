import ContainerizationError
import Synchronization
import Testing
@testable import RuntimeXPC

@Suite("XPC 接続の作り直し")
struct ReconnectingClientTests {
    final class Counter: Sendable {
        private let count = Mutex(0)
        func next() -> Int { count.withLock { $0 += 1; return $0 } }
    }

    private let connectionError = ContainerizationError(.interrupted, message: "XPC connection error: Connection invalid")

    @Test("接続エラーのあとは、次の呼び出しから新しい接続を使う")
    func replacesClientAfterConnectionError() async throws {
        let client = ReconnectingClient(make: Counter().next)

        await #expect(throws: ContainerizationError.self) {
            try await client.run { _ in throw connectionError }
        }

        #expect(try await client.run { $0 } == 2)
    }

    @Test("別のエラーに包まれた接続エラーでも作り直す")
    func replacesClientWhenCauseIsConnectionError() async throws {
        let client = ReconnectingClient(make: Counter().next)
        let wrapped = ContainerizationError(.internalError, message: "failed to list containers", cause: connectionError)

        _ = try? await client.run { _ in throw wrapped }

        #expect(try await client.run { $0 } == 2)
    }

    @Test("接続以外のエラーでは接続を使い続ける")
    func keepsClientForOtherErrors() async throws {
        let client = ReconnectingClient(make: Counter().next)

        _ = try? await client.run { _ in throw ContainerizationError(.notFound, message: "container not found") }

        #expect(try await client.run { $0 } == 1)
    }
}
