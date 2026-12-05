import Foundation

/// パイプの出力を上限付きで集める。上限を超えた分は読み捨てる（読まないとパイプが詰まり、プロセスが書き込みで止まるため）。
/// readabilityHandlerで非同期に読むのは、バックグラウンドの子プロセスがパイプを開いたままにしてもEOF待ちで固まらないようにするため。
final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let limit: Int
    private var buffer = Data()
    private var isTruncatedStorage = false
    private var isFinishedStorage = false

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
        handle.readabilityHandler = { [weak self] readable in
            self?.append(readable.availableData)
        }
    }

    var isFinished: Bool { lock.withLock { isFinishedStorage } }

    /// 集めた出力を返し、以後の読み取りをやめる。
    func finish() -> (text: String, isTruncated: Bool) {
        handle.readabilityHandler = nil
        return lock.withLock {
            isFinishedStorage = true
            return (String(decoding: buffer, as: UTF8.self), isTruncatedStorage)
        }
    }

    private func append(_ chunk: Data) {
        lock.withLock {
            guard !chunk.isEmpty else {
                isFinishedStorage = true
                return
            }
            let remaining = limit - buffer.count
            if chunk.count > remaining {
                isTruncatedStorage = true
            }
            if remaining > 0 {
                buffer.append(chunk.prefix(remaining))
            }
        }
        if chunk.isEmpty {
            handle.readabilityHandler = nil
        }
    }
}
