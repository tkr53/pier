import ContainerizationError
import Synchronization

/// apiserver が止まっている間に作った XPC 接続は、後で apiserver が起動しても無効のまま回復しない。
/// 接続エラーが起きたら、次の呼び出しから新しい接続を使う。失敗した呼び出しは、create など2回実行すると困る操作があるためやり直さない。
final class ReconnectingClient<Client: Sendable>: Sendable {
    private let make: @Sendable () -> Client
    private let current: Mutex<Client>

    init(make: @escaping @Sendable () -> Client) {
        self.make = make
        current = Mutex(make())
    }

    func run<Result>(_ body: (Client) async throws -> Result) async throws -> Result {
        let client = current.withLock { $0 }
        do {
            return try await body(client)
        } catch where Self.isConnectionError(error) {
            current.withLock { $0 = make() }
            throw error
        }
    }

    /// ContainerClient は XPC の接続エラーを interrupted にし、呼び出し側の文脈を足すときは cause に包む。
    private static func isConnectionError(_ error: any Error) -> Bool {
        guard let error = error as? ContainerizationError else { return false }
        if error.isCode(.interrupted) { return true }
        return error.cause.map(isConnectionError) ?? false
    }
}
