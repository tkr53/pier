import Foundation
import Testing
@testable import ComposeKit

@Suite("healthcheck・depends_on の条件・build の解析")
struct ComposeHealthAndBuildTests {
    private func service(_ yaml: String) throws -> ComposeService {
        try #require(ComposeParser.parse("services:\n  db:\n    image: postgres\n  app:\n    image: alpine\n" + yaml).services["app"])
    }

    @Test("healthcheckの各形式と時間の書式を読む")
    func parsesHealthcheck() throws {
        let check = try #require(try service("""
            healthcheck:
              test: ["CMD", "pg_isready", "-U", "app"]
              interval: 1m30s
              timeout: 500ms
              retries: 5
              start_period: 10s

        """).healthcheck)

        #expect(check.command == ["pg_isready", "-U", "app"])
        #expect(check.interval == .seconds(90))
        #expect(check.timeout == .milliseconds(500))
        #expect(check.retries == 5)
        #expect(check.startPeriod == .seconds(10))
    }

    @Test("CMD-SHELLと文字列はシェル経由、NONEとdisableは無効、省略時は既定値")
    func parsesHealthcheckVariants() throws {
        #expect(try service("    healthcheck:\n      test: [\"CMD-SHELL\", \"curl -f localhost || exit 1\"]\n").healthcheck?.command
            == ["/bin/sh", "-c", "curl -f localhost || exit 1"])
        let defaults = try #require(try service("    healthcheck:\n      test: curl -f localhost\n").healthcheck)
        #expect(defaults.command == ["/bin/sh", "-c", "curl -f localhost"])
        #expect(defaults.interval == .seconds(30))
        #expect(defaults.retries == 3)
        #expect(try service("    healthcheck:\n      test: [\"NONE\"]\n").healthcheck == nil)
        #expect(try service("    healthcheck:\n      disable: true\n").healthcheck == nil)
    }

    @Test("不正な時間の書式・あふれる値・上限を超える値はエラーにする", arguments: ["10", "1h-2m", "abc", "9999999999999h", "25h"])
    func rejectsInvalidDuration(_ value: String) {
        #expect(throws: (any Error).self) { try service("    healthcheck:\n      test: [\"CMD\", \"true\"]\n      interval: \"\(value)\"\n") }
    }

    @Test("depends_onのservice_healthyを読み分ける")
    func parsesDependencyConditions() throws {
        let app = try service("""
            depends_on:
              db:
                condition: service_healthy

        """)
        #expect(app.dependsOn == ["db"])
        #expect(app.healthyDependencies == ["db"])
        #expect(try service("    depends_on: [db]\n").healthyDependencies.isEmpty)
    }

    @Test("depends_onのservice_completed_successfullyを読み分ける")
    func parsesCompletedCondition() throws {
        let app = try service("""
            depends_on:
              db:
                condition: service_completed_successfully

        """)
        #expect(app.dependsOn == ["db"])
        #expect(app.completedDependencies == ["db"])
        #expect(app.healthyDependencies.isEmpty)
    }

    @Test("知らない条件はエラーにする")
    func rejectsUnsupportedCondition() {
        #expect(throws: (any Error).self) {
            try service("    depends_on:\n      db:\n        condition: service_ready\n")
        }
    }

    @Test("buildは文字列とマップの両方を受け付け、相対パスはComposeファイル基準にする")
    func parsesBuild() throws {
        let short = try #require(try service("    build: ./app\n").build)
        #expect(short == ComposeBuild(context: "./app"))

        let project = try ComposeParser.parse("""
            services:
              app:
                build:
                  context: ../src
                  dockerfile: Containerfile
                  target: api
            """)
        let resolved = project.resolvingHostPaths(relativeTo: URL(fileURLWithPath: "/work/shop"))
        #expect(resolved.services["app"]?.build == ComposeBuild(context: "/work/src", dockerfile: "Containerfile", target: "api"))
    }

    @Test("retriesの上限を超える値はエラーにする")
    func rejectsTooManyRetries() {
        #expect(throws: (any Error).self) { try service("    healthcheck:\n      test: [\"CMD\", \"true\"]\n      retries: 100000\n") }
    }
}
