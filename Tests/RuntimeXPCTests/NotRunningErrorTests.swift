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

        #expect(XPCContainerRuntime.indicatesNotRunning(error, id: "shop-migrate"))
    }

    @Test("apiserver がまだ動いていると思っている間に、中のランタイムが先に断った失敗も止まっていたとみなす")
    func detectsRuntimeNotRunningCause() {
        // apple/container 1.7.1 で、すぐ終わるサービスに /etc/hosts を書いたときに実際に返ってきた文章
        let error = FlattenedError(description: #"internalError: "failed to copy into container c14ok-quick" (cause: "internalError: "failed to copy into container c14ok-quick (cause: "invalidState: "cannot copyIn: container is not running"")"")"#)
        let otherContainer = FlattenedError(description: #"internalError: "failed to copy into container sbx-2" (cause: "internalError: "failed to copy into container sbx-2 (cause: "invalidState: "cannot copyIn: container is not running"")"")"#)

        #expect(XPCContainerRuntime.indicatesNotRunning(error, id: "c14ok-quick"))
        #expect(!XPCContainerRuntime.indicatesNotRunning(otherContainer, id: "sbx-1"))
    }

    @Test("判定用の文言をまるごと含むパスで中のコピーが失敗しても、止まっていたとみなさない")
    func ignoresFullPhraseEmbeddedInPath() {
        // 中のコピーの失敗理由には書き込み先のパスが入りうる。パスに判定用の文言をまるごと仕込まれた場合
        let embedded = #"failed to copy into container sbx-1 (cause: "invalidState: "cannot copyIn: container is not running"")"#
        let error = FlattenedError(description: #"internalError: "failed to copy into container sbx-1" (cause: "internalError: "failed to copy into container sbx-1 (cause: "internalError: "open /work/\#(embedded): permission denied"")"")"#)

        #expect(!XPCContainerRuntime.indicatesNotRunning(error, id: "sbx-1"))
    }

    @Test("ほかの理由の失敗は止まっていたとみなさない")
    func ignoresOtherFailures() {
        let error = FlattenedError(description: #"internalError: "failed to copy into container shop-db" (cause: "permission denied")"#)

        #expect(!XPCContainerRuntime.indicatesNotRunning(error, id: "shop-db"))
    }

    @Test("書き込み先のパスなどに同じ言葉が入っていても、apiserver の言い回しと ID が合わなければ止まっていたとみなさない")
    func ignoresPhraseOutsideDaemonMessage() {
        // sandbox_write_file の書き込み先はエージェントが決めるので、エラーの文章に任意の文字列が混ざりうる
        let error = FlattenedError(description: #"internalError: "failed to copy /work/is not running into container sbx-1" (cause: "permission denied")"#)
        let otherContainer = FlattenedError(description: #"internalError: "failed to copy" (cause: "invalidState: "container sbx-2 is not running"")"#)

        #expect(!XPCContainerRuntime.indicatesNotRunning(error, id: "sbx-1"))
        #expect(!XPCContainerRuntime.indicatesNotRunning(otherContainer, id: "sbx-1"))
    }
}
