import Foundation
import Testing
@testable import ComposeKit

@Suite("command と volumes の解析")
struct ComposeServiceOptionsTests {
    private func service(_ yaml: String) throws -> ComposeService {
        try #require(ComposeParser.parse("services:\n  app:\n    image: alpine\n" + yaml).services["app"])
    }

    @Test("commandはリストでも文字列でも受け付け、文字列はシェルと同じ規則で分ける")
    func parsesCommand() throws {
        #expect(try service("    command: [\"echo\", \"a b\"]\n").command == ["echo", "a b"])
        #expect(try service("    command: python -c 'print(\"hi there\")' --flag=\"x y\"\n").command
            == ["python", "-c", "print(\"hi there\")", "--flag=x y"])
        #expect(try service("").command == nil)
    }

    @Test("閉じていない引用符はエラーにする")
    func rejectsUnterminatedQuote() {
        #expect(throws: (any Error).self) { try service("    command: echo 'oops\n") }
    }

    @Test("volumesの短い書式を種類ごとに解釈する")
    func parsesShortVolumes() throws {
        let volumes = try service("""
            volumes:
              - ./data:/var/data
              - /abs/path:/opt:ro
              - cache:/cache
              - /scratch

        """).volumes

        #expect(volumes == [
            ComposeVolume(source: .hostPath("./data"), target: "/var/data"),
            ComposeVolume(source: .hostPath("/abs/path"), target: "/opt", isReadOnly: true),
            ComposeVolume(source: .named("cache"), target: "/cache"),
            ComposeVolume(source: .anonymous, target: "/scratch"),
        ])
    }

    @Test("volumesの長い書式も受け付ける")
    func parsesLongVolumes() throws {
        let volumes = try service("""
            volumes:
              - type: bind
                source: ./src
                target: /app
                read_only: true
              - type: volume
                source: db
                target: /var/lib/db

        """).volumes

        #expect(volumes == [
            ComposeVolume(source: .hostPath("./src"), target: "/app", isReadOnly: true),
            ComposeVolume(source: .named("db"), target: "/var/lib/db"),
        ])
    }

    @Test("不明なマウントモードと相対パスのマウント先はエラーにする", arguments: ["./a:/b:zz", "./a:b"])
    func rejectsInvalidVolume(_ entry: String) {
        #expect(throws: (any Error).self) { try service("    volumes: [\"\(entry)\"]\n") }
    }

    @Test("長い書式でもマウント先やボリューム名の区切り文字は拒否する", arguments: [
        "- type: volume\n          target: \"/a:/b\"",
        "- type: volume\n          source: \"x:/etc\"\n          target: /data",
        "- type: volume\n          source: \"../x\"\n          target: /data",
        "- \"/scratch dir\"",
    ])
    func rejectsSeparatorsInLongSyntax(_ entry: String) {
        #expect(throws: (any Error).self) { try service("    volumes:\n        \(entry)\n") }
    }

    @Test("ホストの相対パスはComposeファイルのディレクトリを基準に絶対パスにする")
    func resolvesRelativeHostPaths() throws {
        let project = try ComposeParser.parse("""
            services:
              app:
                image: alpine
                volumes: ["./data:/data", "../shared:/shared", "cache:/cache"]
            """)

        let resolved = project.resolvingHostPaths(relativeTo: URL(fileURLWithPath: "/work/shop"))

        #expect(resolved.services["app"]?.volumes.map(\.source) == [
            .hostPath("/work/shop/data"), .hostPath("/work/shared"), .named("cache"),
        ])
    }
}
