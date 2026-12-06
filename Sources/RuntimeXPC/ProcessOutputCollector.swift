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
            guard let self, !self.isFinished else { return }
            switch Self.readChunk(from: readable) {
            case .success(let chunk): self.append(chunk)
            case .failure: self.markReadFailed()
            }
        }
    }

    private static let chunkSize = 64 * 1024

    /// availableData は記述子が閉じられていると Objective-C の例外を投げてプロセスごと落ちる。
    /// 集め終わった後に読み取りの通知が遅れて届くとそうなるため、エラーを返す read(upToCount:) を使う。読み終わりは空の Data。
    static func readChunk(from handle: FileHandle) -> Result<Data, any Error> {
        Result { try handle.read(upToCount: chunkSize) ?? Data() }
    }

    /// 途中までの出力を完全なものとして返さないよう、切り詰めた扱いにして読み取りをやめる。
    private func markReadFailed() {
        lock.withLock {
            isTruncatedStorage = true
            isFinishedStorage = true
        }
        handle.readabilityHandler = nil
    }

    var isFinished: Bool { lock.withLock { isFinishedStorage } }

    /// 集めた出力を返し、以後の読み取りをやめる。
    func finish() -> (data: Data, isTruncated: Bool) {
        handle.readabilityHandler = nil
        return lock.withLock {
            isFinishedStorage = true
            return (buffer, isTruncatedStorage)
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
