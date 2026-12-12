import ComposeKit
import Testing
@testable import PierCore

@Suite("compose check")
struct ComposeCheckTests {
    private func check(_ yaml: String) -> [ComposeCheckFinding] {
        ComposeOrchestrator.check(yaml, projectName: "shop")
    }

    @Test("問題のないファイルでは何も返さない")
    func returnsNothingForCleanFile() {
        #expect(check("""
            services:
              db:
                image: postgres:17
                volumes: [data:/var/lib/postgresql/data]
            """) == [])
    }

    @Test("YAML として読めなければ、それだけを返す")
    func reportsUnreadableYAML() {
        let findings = check("services: [")
        #expect(findings.count == 1)
        guard case .unreadable = findings.first else {
            Issue.record("unreadable 以外: \(findings)")
            return
        }
    }

    @Test("型が合わず解析できなくても、無視されるキーは調べる")
    func reportsIgnoredKeysEvenWhenDecodingFails() {
        let findings = check("""
            services:
              app:
                image: alpine
                ports: 8080
                user: "1000"
            """)
        #expect(findings.count == 2)
        #expect(findings.contains(.ignoredKey(IgnoredComposeKey(service: "app", key: "user"))))
        #expect(findings.first?.severity == .error)
    }

    @Test("up が起動前に断る構成は、up と同じエラーで返す")
    func reportsWhatUpWouldReject() {
        #expect(check("""
            services:
              a:
                image: postgres:17
                volumes: [data:/data]
              b:
                image: postgres:17
                volumes: [data:/data]
            """) == [.rejectedBeforeStartup(.sharedNamedVolume(volume: "data", services: ["a", "b"]))])
        #expect(check("""
            services:
              web:
                image: nginx:1.27
                networks: [front]
            """) == [.rejectedBeforeStartup(.undefinedNetwork(service: "web", network: "front"))])
    }

    @Test("タグがないか latest のイメージを警告する。ダイジェストやレジストリのポートは誤認しない")
    func warnsAboutUnpinnedImages() {
        #expect(check("""
            services:
              a:
                image: postgres
              b:
                image: localstack/localstack:latest
              c:
                image: localhost:5000/app
              d:
                image: localhost:5000/app:1.0
              e:
                image: redis@sha256:0123456789abcdef
            """) == [
            .unpinnedImage(service: "a", image: "postgres"),
            .unpinnedImage(service: "b", image: "localstack/localstack:latest"),
            .unpinnedImage(service: "c", image: "localhost:5000/app"),
        ])
    }

    @Test("build とホストのパスのマウントは、MCP からは断られることを知らせる")
    func notesWhatAgentsCannotRun() {
        let findings = check("""
            services:
              app:
                build: .
                volumes:
                  - ./src:/app
                  - /var/run/docker.sock:/var/run/docker.sock
            """)
        #expect(findings == [
            .buildRejectedByAgents(service: "app"),
            .hostPathRejectedByAgents(service: "app", path: "./src"),
            .hostPathRejectedByAgents(service: "app", path: "/var/run/docker.sock"),
        ])
        #expect(findings.allSatisfy { $0.severity == .note })
    }
}
