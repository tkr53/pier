import Foundation
import Testing
@testable import RuntimeXPC

@Suite("止まっていたことを示すエラーの判定")
struct NotRunningErrorTests {
    struct FlattenedError: Error, CustomStringConvertible {
        let description: String
    }

    @Test("XPC で原因が文章になったコピーの失敗から、止まっていたことを読み取る")
    func detectsNotRunningCause() {
        // apple/container 1.7.1 で、終わったばかりのコンテナに copyIn したときに実際に返ってきた文章
        let error = FlattenedError(description: #"internalError: "failed to copy into container shop-migrate" (cause: "invalidState: "container shop-migrate is not running"")"#)

        #expect(XPCContainerRuntime.indicatesNotRunning(error))
    }

    @Test("ほかの理由の失敗は止まっていたとみなさない")
    func ignoresOtherFailures() {
        let error = FlattenedError(description: #"internalError: "failed to copy into container shop-db" (cause: "permission denied")"#)

        #expect(!XPCContainerRuntime.indicatesNotRunning(error))
    }
}
