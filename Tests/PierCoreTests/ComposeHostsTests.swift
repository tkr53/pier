import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("Compose: サービス名の解決")
struct ComposeHostsTests {
    private func hosts(of id: String, in runtime: InMemoryContainerRuntime) async throws -> String {
        String(decoding: try await runtime.readFile(id: id, path: "/etc/hosts", maxBytes: 65_536), as: UTF8.self)
    }

    @Test("各コンテナの/etc/hostsにプロジェクト内の全サービスを書き込み、元の内容は残す")
    func writesAllServicesToEveryContainer() async throws {
        let runtime = InMemoryContainerRuntime()
        let project = ComposeProject(services: [
            "db": ComposeService(image: "postgres"),
            "web": ComposeService(image: "nginx", dependsOn: ["db"]),
        ])

        try await ComposeOrchestrator(runtime: runtime).up(project, projectName: "shop")

        let addresses = Dictionary(uniqueKeysWithValues: try await runtime.list().map { ($0.id, $0.ipv4Address ?? "") })
        for id in ["shop-db", "shop-web"] {
            let contents = try await hosts(of: id, in: runtime)
            #expect(contents.contains("\(addresses["shop-db"]!) db"))
            #expect(contents.contains("\(addresses["shop-web"]!) web"))
        }
    }

    @Test("upし直すと前回書いた行を入れ替え、イメージ由来の行は保つ")
    func replacesPreviousBlock() async throws {
        let runtime = InMemoryContainerRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        let project = ComposeProject(services: ["db": ComposeService(image: "postgres")])
        try await orchestrator.up(project, projectName: "p")
        let original = "127.0.0.1 localhost\n"
        let current = try await hosts(of: "p-db", in: runtime)
        try await runtime.writeFile(id: "p-db", path: "/etc/hosts", contents: Data((original + current).utf8))

        try await runtime.stop(id: "p-db")
        try await orchestrator.up(project, projectName: "p")

        let contents = try await hosts(of: "p-db", in: runtime)
        let newAddress = try #require(try await runtime.list().first?.ipv4Address)
        #expect(contents.hasPrefix(original))
        #expect(contents.components(separatedBy: " db\n").count == 2)
        #expect(contents.contains("\(newAddress) db"))
    }

    @Test("元の内容に localhost がなければ補い、あれば重ねて書かない", arguments: [
        ("", 1),
        ("127.0.0.1 localhost\n10.0.0.5 abc\n", 1),
        ("127.0.0.1\tlocalhost localhost.localdomain\n", 1),
    ])
    func keepsLocalhostResolvable(existing: String, expectedLocalhostLines: Int) {
        let merged = HostsFile.merging(existing, entries: [(service: "db", address: "10.0.0.2")])

        let localhostLines = merged.split(separator: "\n").filter { line in
            line.split(whereSeparator: \.isWhitespace).dropFirst().contains("localhost")
        }
        #expect(localhostLines.count == expectedLocalhostLines)
        #expect(merged.contains("10.0.0.2 db"))
    }

    /// distroless のように head のないイメージでは exec による読み取りが失敗する状況を再現する。
    actor UnreadableHostsRuntime: ContainerRuntime {
        let inner = InMemoryContainerRuntime()
        struct ExecutableNotFound: Error {}
        func list() async throws -> [ContainerSummary] { try await inner.list() }
        func create(_ spec: ContainerSpec) async throws { try await inner.create(spec) }
        func start(id: String) async throws { try await inner.start(id: id) }
        func stop(id: String) async throws { try await inner.stop(id: id) }
        func delete(id: String) async throws { try await inner.delete(id: id) }
        func logs(id: String, tailLines: Int) async throws -> [String] { try await inner.logs(id: id, tailLines: tailLines) }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult { try await inner.exec(id: id, command: command, timeout: timeout) }
        func writeFile(id: String, path: String, contents: Data) async throws { try await inner.writeFile(id: id, path: path, contents: contents) }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { throw ExecutableNotFound() }
        func stats(id: String) async throws -> ContainerMetrics { try await inner.stats(id: id) }
    }

    @Test("/etc/hosts を読めないイメージでも止めずに書き込み、localhost を補う")
    func writesHostsWhenUnreadable() async throws {
        let runtime = UnreadableHostsRuntime()
        let project = ComposeProject(services: ["collector": ComposeService(image: "otel/collector")])

        try await ComposeOrchestrator(runtime: runtime).up(project, projectName: "p")

        let contents = String(decoding: try await runtime.inner.readFile(id: "p-collector", path: "/etc/hosts", maxBytes: 65_536), as: UTF8.self)
        #expect(contents.contains("127.0.0.1 localhost"))
        #expect(contents.contains(" collector"))
    }

    /// 一覧では動いているのに、書き込みの時には止まっている（apple/container の状態反映の遅れ）状況を再現する。
    actor FailingHostsWriteRuntime: ContainerRuntime {
        let inner = InMemoryContainerRuntime()
        let failingID: String
        let writeError: any Error
        init(failingID: String, writeError: any Error) {
            self.failingID = failingID
            self.writeError = writeError
        }
        func list() async throws -> [ContainerSummary] { try await inner.list() }
        func create(_ spec: ContainerSpec) async throws { try await inner.create(spec) }
        func start(id: String) async throws { try await inner.start(id: id) }
        func stop(id: String) async throws { try await inner.stop(id: id) }
        func delete(id: String) async throws { try await inner.delete(id: id) }
        func logs(id: String, tailLines: Int) async throws -> [String] { try await inner.logs(id: id, tailLines: tailLines) }
        func exec(id: String, command: [String], timeout: Duration) async throws -> ExecResult { try await inner.exec(id: id, command: command, timeout: timeout) }
        func writeFile(id: String, path: String, contents: Data) async throws {
            if id == failingID { throw writeError }
            try await inner.writeFile(id: id, path: path, contents: contents)
        }
        func readFile(id: String, path: String, maxBytes: Int) async throws -> Data { try await inner.readFile(id: id, path: path, maxBytes: maxBytes) }
        func stats(id: String) async throws -> ContainerMetrics { try await inner.stats(id: id) }
    }

    actor EventRecorder {
        private(set) var events: [ComposeEvent] = []
        func record(_ event: ComposeEvent) { events.append(event) }
    }

    private let twoServices = ComposeProject(services: [
        "db": ComposeService(image: "postgres"),
        "web": ComposeService(image: "nginx"),
    ])

    @Test("一覧で動いていても書き込み時に止まっていたコンテナは飛ばし、他のコンテナは書き込む")
    func skipsContainerThatStoppedBeforeWrite() async throws {
        let runtime = FailingHostsWriteRuntime(failingID: "p-db", writeError: ContainerRuntimeError.notRunning(id: "p-db"))
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime).up(twoServices, projectName: "p") { await recorder.record($0) }

        let contents = String(decoding: try await runtime.inner.readFile(id: "p-web", path: "/etc/hosts", maxBytes: 65_536), as: UTF8.self)
        #expect(contents.contains(" db"))
        let warnings = await recorder.events.filter { if case .hostsUpdateFailed = $0 { true } else { false } }
        #expect(warnings.isEmpty)
    }

    @Test("/etc/hosts の書き込みに失敗しても up は止めず、警告のイベントを出す")
    func warnsWhenHostsWriteFails() async throws {
        struct CopyFailed: Error, CustomStringConvertible { var description: String { "copy failed" } }
        let runtime = FailingHostsWriteRuntime(failingID: "p-db", writeError: CopyFailed())
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime).up(twoServices, projectName: "p") { await recorder.record($0) }

        #expect(await recorder.events.contains(.hostsUpdateFailed(containerID: "p-db", reason: "copy failed")))
        let contents = String(decoding: try await runtime.inner.readFile(id: "p-web", path: "/etc/hosts", maxBytes: 65_536), as: UTF8.self)
        #expect(contents.contains(" db"))
    }

    @Test("各サービスにプロジェクトごとの DNS の別名と検索ドメインを付け、DNS に使えない名前には付けない")
    func assignsDNSAliases() async throws {
        let runtime = InMemoryContainerRuntime()
        let project = ComposeProject(services: [
            "db": ComposeService(image: "postgres"),
            "my_worker": ComposeService(image: "alpine"),
        ])

        try await ComposeOrchestrator(runtime: runtime).up(project, projectName: "shop")

        let database = try #require(await runtime.spec(for: "shop-db"))
        #expect(database.networkAliases == ["db.shop.pier"])
        #expect(database.dnsSearchDomains == ["shop.pier"])
        let worker = try #require(await runtime.spec(for: "shop-my_worker"))
        #expect(worker.networkAliases.isEmpty)
        #expect(worker.dnsSearchDomains == ["shop.pier"])
    }
}
