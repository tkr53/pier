import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("FileActivityLog")
struct FileActivityLogTests {
    private func makeLogURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pier-activity-\(UUID().uuidString)")
            .appendingPathComponent("activity.jsonl")
    }

    private func makeEvent(_ target: String, actor: ActivityActor = .cli) -> ActivityEvent {
        ActivityEvent(actor: actor, action: .start, target: target)
    }

    @Test("追記したイベントを古い順で読み出せる")
    func appendsAndReadsInOrder() async throws {
        let log = FileActivityLog(url: makeLogURL())

        await log.append(makeEvent("a"))
        await log.append(makeEvent("b", actor: .mcp))

        let events = try await log.recent(limit: 10)
        #expect(events.map(\.target) == ["a", "b"])
        #expect(events.last?.actor == .mcp)
    }

    @Test("件数を指定すると新しいものから指定件数だけ返す")
    func returnsMostRecentEvents() async throws {
        let log = FileActivityLog(url: makeLogURL())
        for index in 1...5 { await log.append(makeEvent("c\(index)")) }

        #expect(try await log.recent(limit: 2).map(\.target) == ["c4", "c5"])
    }

    @Test("壊れた行は読み飛ばす")
    func skipsMalformedLines() async throws {
        let url = makeLogURL()
        let log = FileActivityLog(url: url)
        await log.append(makeEvent("ok1"))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json\n".utf8))
        try handle.close()
        await log.append(makeEvent("ok2"))

        #expect(try await log.recent(limit: 10).map(\.target) == ["ok1", "ok2"])
    }

    @Test("ファイルが上限を超えたらローテーションし、新しいファイルに追記を続ける")
    func rotatesWhenFileExceedsLimit() async throws {
        let url = makeLogURL()
        let log = FileActivityLog(url: url, maxFileBytes: 300)
        for index in 1...10 { await log.append(makeEvent("r\(index)")) }

        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        #expect(size <= 300)
        #expect(FileManager.default.fileExists(atPath: url.path + ".1"))
        #expect(try await log.recent(limit: 1).map(\.target) == ["r10"])
    }

    @Test("ログファイルがまだなければ空を返す")
    func returnsEmptyWhenFileIsMissing() async throws {
        #expect(try await FileActivityLog(url: makeLogURL()).recent(limit: 10).isEmpty)
    }
}

@Suite("ActivityRecordingRuntime")
struct ActivityRecordingRuntimeTests {
    actor MemoryLog: ActivityLog {
        private(set) var events: [ActivityEvent] = []
        func append(_ event: ActivityEvent) { events.append(event) }
        func recent(limit: Int) -> [ActivityEvent] { Array(events.suffix(limit)) }
    }

    @Test("状態を変える操作を操作者つきで記録する")
    func recordsMutatingOperationsWithActor() async throws {
        let log = MemoryLog()
        let runtime = ActivityRecordingRuntime(base: InMemoryContainerRuntime(), log: log, actor: .mcp)

        try await runtime.create(ContainerSpec(id: "web", image: "nginx"))
        try await runtime.start(id: "web")
        try await runtime.stop(id: "web")
        try await runtime.delete(id: "web")

        let events = await log.events
        #expect(events.map(\.action) == [.create, .start, .stop, .delete])
        #expect(events.allSatisfy { $0.actor == .mcp && $0.target == "web" && $0.isSuccess })
        #expect(events.first?.detail == "nginx")
    }

    @Test("GUIが定期的に呼ぶ読み取り操作は記録しない")
    func doesNotRecordReads() async throws {
        let log = MemoryLog()
        let base = InMemoryContainerRuntime()
        try await base.create(ContainerSpec(id: "web", image: "nginx"))
        try await base.start(id: "web")
        let runtime = ActivityRecordingRuntime(base: base, log: log, actor: .gui)

        _ = try await runtime.list()
        _ = try await runtime.logs(id: "web", tailLines: 10)
        _ = try await runtime.stats(id: "web")

        #expect(await log.events.isEmpty)
    }

    @Test("失敗した操作もエラー内容つきで記録し、エラーは呼び出し元に返す")
    func recordsFailureAndRethrows() async throws {
        let log = MemoryLog()
        let runtime = ActivityRecordingRuntime(base: InMemoryContainerRuntime(), log: log, actor: .cli)

        await #expect(throws: ContainerRuntimeError.notFound(id: "ghost")) {
            try await runtime.start(id: "ghost")
        }

        let event = try #require(await log.events.first)
        #expect(event.isSuccess == false)
        #expect(event.errorMessage != nil)
    }

    @Test("execの記録では秘密になりうる値を伏せる", arguments: [
        (["curl", "-H", "Authorization: Bearer abc123", "https://api"], "curl -H *** https://api"),
        (["env", "API_TOKEN=abc123", "run"], "env API_TOKEN=*** run"),
        (["mysql", "--password=abc123"], "mysql --password=***"),
        (["mysql", "-p", "abc123", "db"], "mysql -p *** db"),
        (["git", "clone", "https://user:abc123@host/repo"], "git clone https://***@host/repo"),
    ])
    func redactsSecretsInExecDetail(command: [String], expected: String) async throws {
        let log = MemoryLog()
        let base = InMemoryContainerRuntime()
        try await base.create(ContainerSpec(id: "box", image: "alpine"))
        try await base.start(id: "box")
        let runtime = ActivityRecordingRuntime(base: base, log: log, actor: .mcp)

        _ = try await runtime.exec(id: "box", command: command, timeout: .seconds(5))

        let detail = try #require(await log.events.first?.detail)
        #expect(detail == "\(expected) → exit 0")
    }

    @Test("サンドボックスからのファイル読み出しはパスとサイズを記録する")
    func recordsReadFileWithoutContents() async throws {
        let log = MemoryLog()
        let base = InMemoryContainerRuntime()
        try await base.create(ContainerSpec(id: "box", image: "alpine"))
        try await base.start(id: "box")
        try await base.writeFile(id: "box", path: "/work/out.txt", contents: Data("SECRET".utf8))
        let runtime = ActivityRecordingRuntime(base: base, log: log, actor: .mcp)

        _ = try await runtime.readFile(id: "box", path: "/work/out.txt", maxBytes: 100)

        let event = try #require(await log.events.first)
        #expect(event.action == .readFile)
        #expect(event.detail == "/work/out.txt (6 bytes)")
    }

    @Test("execはコマンドと終了コードを記録し、ファイル書き込みは中身を記録しない")
    func recordsExecAndWriteWithoutContents() async throws {
        let log = MemoryLog()
        let base = InMemoryContainerRuntime()
        await base.setExecHandler { _, _ in ExecResult(exitCode: 3) }
        try await base.create(ContainerSpec(id: "box", image: "alpine"))
        try await base.start(id: "box")
        let runtime = ActivityRecordingRuntime(base: base, log: log, actor: .mcp)

        _ = try await runtime.exec(id: "box", command: ["ls", "-la"], timeout: .seconds(5))
        try await runtime.writeFile(id: "box", path: "/work/secret.txt", contents: Data("TOKEN=abc".utf8))

        let events = await log.events
        #expect(events.map(\.action) == [.exec, .writeFile])
        #expect(events[0].detail == "ls -la → exit 3")
        #expect(events[1].detail == "/work/secret.txt (9 bytes)")
        #expect(!(events[1].detail ?? "").contains("TOKEN"))
    }
}
