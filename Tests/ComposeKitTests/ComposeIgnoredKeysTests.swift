import Testing
@testable import ComposeKit

@Suite("無視されるキーの検出")
struct ComposeIgnoredKeysTests {
    @Test("トップレベルとサービスの未対応のキーを、書かれた順に返す")
    func findsIgnoredKeysInDocumentOrder() throws {
        let keys = try ComposeParser.ignoredKeys(in: """
            name: shop
            services:
              web:
                image: nginx
                user: "1000"
                extra_hosts:
                  - "host.docker.internal:host-gateway"
              db:
                image: postgres
                container_name: shop-db
            configs:
              app:
                file: ./app.conf
            """)

        #expect(keys == [
            IgnoredComposeKey(service: nil, key: "name"),
            IgnoredComposeKey(service: "web", key: "user"),
            IgnoredComposeKey(service: "web", key: "extra_hosts"),
            IgnoredComposeKey(service: "db", key: "container_name"),
            IgnoredComposeKey(service: nil, key: "configs"),
        ])
    }

    @Test("対応しているキーと、書いても害のない version・volumes は返さない")
    func skipsSupportedKeys() throws {
        let keys = try ComposeParser.ignoredKeys(in: """
            version: "3.8"
            services:
              app:
                image: alpine
                build: .
                ports: ["8080:80"]
                environment: { A: "1" }
                depends_on: [db]
                command: ["sleep", "1"]
                volumes: [data:/data]
                healthcheck: { test: ["CMD", "true"] }
                restart: always
                networks: [default]
              db:
                image: postgres
            volumes:
              data:
            networks:
              default:
            """)

        #expect(keys.isEmpty)
    }

    @Test("services がない、または形が違うファイルでも落ちずに分かる範囲で返す")
    func toleratesUnexpectedShapes() throws {
        #expect(try ComposeParser.ignoredKeys(in: "") == [])
        #expect(try ComposeParser.ignoredKeys(in: "services: [a, b]\nx-common: 1") == [IgnoredComposeKey(service: nil, key: "x-common")])
    }
}
