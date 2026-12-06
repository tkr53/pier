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
}
