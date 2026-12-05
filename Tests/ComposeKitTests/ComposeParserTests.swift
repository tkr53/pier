import Testing
@testable import ComposeKit

@Suite("ComposeParser")
struct ComposeParserTests {
    @Test("imageだけのサービスを解析できる")
    func parsesServiceWithImageOnly() throws {
        let yaml = """
        services:
          web:
            image: nginx:latest
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services.count == 1)
        #expect(project.services["web"]?.image == "nginx:latest")
    }

    @Test("portsを解析できる")
    func parsesPorts() throws {
        let yaml = """
        services:
          web:
            image: nginx
            ports:
              - "8080:80"
              - "443:443"
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["web"]?.ports == ["8080:80", "443:443"])
    }

    @Test("environmentをマップ形式で解析できる")
    func parsesEnvironmentAsMap() throws {
        let yaml = """
        services:
          db:
            image: postgres
            environment:
              POSTGRES_USER: app
              POSTGRES_PASSWORD: secret
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["db"]?.environment == [
            "POSTGRES_USER": "app",
            "POSTGRES_PASSWORD": "secret",
        ])
    }

    @Test("environmentをリスト形式で解析できる")
    func parsesEnvironmentAsList() throws {
        let yaml = """
        services:
          db:
            image: postgres
            environment:
              - POSTGRES_USER=app
              - DSN=postgres://a:b@db/x?sslmode=disable
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["db"]?.environment == [
            "POSTGRES_USER": "app",
            "DSN": "postgres://a:b@db/x?sslmode=disable",
        ])
    }

    @Test("environmentのリストでキーが空のエントリはクラッシュせずエラーになる", arguments: ["\"\"", "\"=value\""])
    func rejectsEnvironmentEntryWithoutKey(entry: String) {
        let yaml = """
        services:
          db:
            image: postgres
            environment:
              - \(entry)
        """

        #expect(throws: DecodingError.self) {
            try ComposeParser.parse(yaml)
        }
    }

    @Test("environmentの数値は文字列として扱う")
    func parsesNumericEnvironmentValueAsString() throws {
        let yaml = """
        services:
          db:
            image: postgres
            environment:
              PGPORT: 5432
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["db"]?.environment == ["PGPORT": "5432"])
    }

    @Test("depends_onをリスト形式で解析できる")
    func parsesDependsOnAsList() throws {
        let yaml = """
        services:
          web:
            image: app
            depends_on:
              - db
              - cache
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["web"]?.dependsOn == ["db", "cache"])
    }

    @Test("depends_onをマップ形式で解析できる")
    func parsesDependsOnAsMap() throws {
        let yaml = """
        services:
          web:
            image: app
            depends_on:
              db:
                condition: service_healthy
        """

        let project = try ComposeParser.parse(yaml)

        #expect(project.services["web"]?.dependsOn == ["db"])
    }
}
