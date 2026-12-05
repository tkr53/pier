import Testing
@testable import ComposeKit

@Suite("変数展開")
struct ComposeInterpolationTests {
    private let environment = ["SET": "value", "EMPTY": ""]

    @Test("既定値の書式は、未設定と空文字の扱いを Compose 仕様どおりに区別する", arguments: [
        ("${SET}", "value"),
        ("${UNSET}", ""),
        ("$SET/path", "value/path"),
        ("${UNSET:-fallback}", "fallback"),
        ("${EMPTY:-fallback}", "fallback"),
        ("${EMPTY-fallback}", ""),
        ("${SET:+alt}", "alt"),
        ("${EMPTY:+alt}", ""),
        ("${EMPTY+alt}", "alt"),
        ("cost $$5 and $${SET}", "cost $5 and ${SET}"),
        ("price: 5$", "price: 5$"),
    ])
    func interpolates(input: String, expected: String) throws {
        #expect(try ComposeInterpolation.interpolate(input, environment: environment) == expected)
    }

    @Test("必須の書式で値がなければ、メッセージ付きでエラーにする")
    func requiredVariableFails() throws {
        #expect(throws: ComposeInterpolation.Failure.self) { try ComposeInterpolation.interpolate("${EMPTY:?must be set}", environment: environment) }
        #expect(throws: ComposeInterpolation.Failure.self) { try ComposeInterpolation.interpolate("${UNSET?must be set}", environment: environment) }
        #expect(try ComposeInterpolation.interpolate("${EMPTY?must be set}", environment: environment) == "")
    }

    @Test("閉じ括弧のない書式や不正な変数名はエラーにする", arguments: ["${SET", "${}", "${1BAD}", "${SET!x}"])
    func malformedFails(input: String) {
        #expect(throws: ComposeInterpolation.Failure.self) { try ComposeInterpolation.interpolate(input, environment: environment) }
    }

    @Test("値の中だけを展開し、改行や区切りを含む値でもファイルの構造を変えない")
    func parseInterpolatesValuesOnly() throws {
        let project = try ComposeParser.parse("""
            services:
              api:
                image: ${IMAGE:-nginx}
                ports: ["${PORT:-8080}:80"]
                environment:
                  SECRET: ${SECRET}
            """, environment: ["SECRET": "x\n    image: evil\nkey: v"])

        let api = try #require(project.services["api"])
        #expect(project.services.count == 1)
        #expect(api.image == "nginx")
        #expect(api.ports == ["8080:80"])
        #expect(api.environment["SECRET"] == "x\n    image: evil\nkey: v")
    }

    @Test("環境を渡さなければホストの環境変数は使わず、既定値だけで展開する")
    func parseWithoutEnvironmentUsesDefaultsOnly() throws {
        let project = try ComposeParser.parse("""
            services:
              api:
                image: nginx
                environment:
                  HOME_DIR: ${HOME}
                  TOKEN: ${TOKEN:-test}
            """)

        #expect(project.services["api"]?.environment == ["HOME_DIR": "", "TOKEN": "test"])
    }

    @Test(".env はコメントと空行を飛ばし、引用符を外して読む")
    func parsesDotEnv() {
        let values = DotEnv.parse("""
            # comment
            JWT_SECRET=abc=def

            QUOTED="hello world"
            SINGLE='a b'
            export EXPORTED=1
            BROKEN LINE
            """)

        #expect(values == ["JWT_SECRET": "abc=def", "QUOTED": "hello world", "SINGLE": "a b", "EXPORTED": "1"])
    }
}
