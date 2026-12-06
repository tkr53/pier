import Testing
@testable import ComposeKit

@Suite("restart")
struct ComposeRestartPolicyTests {
    @Test("Compose 仕様の値を解釈し、ラベル用の文字列と相互に変換できる", arguments: [
        ("no", ComposeRestartPolicy.no),
        ("always", .always),
        ("unless-stopped", .unlessStopped),
        ("on-failure", .onFailure(maxRetries: nil)),
        ("on-failure:3", .onFailure(maxRetries: 3)),
    ])
    func parses(raw: String, expected: ComposeRestartPolicy) throws {
        let policy = try ComposeRestartPolicy(parsing: raw)
        #expect(policy == expected)
        #expect(try ComposeRestartPolicy(parsing: policy.labelValue) == policy)
    }

    @Test("未知の値や不正な回数はエラーにする", arguments: ["sometimes", "on-failure:x", "on-failure:-1", "on-failure:0"])
    func rejectsInvalid(raw: String) {
        #expect(throws: ComposeRestartPolicy.InvalidPolicy.self) { try ComposeRestartPolicy(parsing: raw) }
    }

    @Test("サービスの restart を読み、省略時は no にする")
    func parsesServiceRestart() throws {
        let project = try ComposeParser.parse("""
            services:
              api:
                image: nginx
                restart: unless-stopped
              job:
                image: alpine
            """)
        #expect(project.services["api"]?.restart == .unlessStopped)
        #expect(project.services["job"]?.restart == ComposeRestartPolicy.no)
    }
}
