import Foundation

/// apple/container の XPC 呼び出しは返事が来るまでキャンセルに応じない。終了待ちを打ち切れるよう、
/// 処理はすぐに始めておき、待つ側だけがキャンセルで先に抜けられるようにする（処理は返事が来るまで残る）。
final class AbandonableResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ operation: @escaping @Sendable () async throws -> Value) {
        Task {
            do {
                complete(.success(try await operation()))
            } catch {
                complete(.failure(error))
            }
        }
    }

    func value() async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if let result {
                        continuation.resume(with: result)
                    } else if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        self.continuation = continuation
                    }
                }
            }
        } onCancel: {
            lock.withLock {
                continuation?.resume(throwing: CancellationError())
                continuation = nil
            }
        }
    }

    private func complete(_ result: Result<Value, any Error>) {
        lock.withLock {
            self.result = result
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
