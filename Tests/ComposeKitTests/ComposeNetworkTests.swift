import Foundation
import Testing
@testable import ComposeKit

@Suite("networks の解析")
struct ComposeNetworkTests {
    @Test("トップレベルの networks は、値なし・internal・external（name つき）を受け付ける")
    func parsesTopLevelNetworks() throws {
        let project = try ComposeParser.parse("""
            services:
              app:
                image: alpine
            networks:
              front:
              back:
                internal: true
              shared:
                external: true
                name: team-net
              legacy:
                external: true
            """)

        #expect(project.networks["front"] == ComposeNetwork())
        #expect(project.networks["back"] == ComposeNetwork(isInternal: true))
        #expect(project.networks["shared"] == ComposeNetwork(externalName: "team-net"))
        #expect(project.networks["legacy"] == ComposeNetwork(externalName: "legacy"))
    }

    @Test("トップレベルの networks がなければ空")
    func defaultsToNoNetworks() throws {
        let project = try ComposeParser.parse("services:\n  app:\n    image: alpine\n")

        #expect(project.networks.isEmpty)
        #expect(project.services["app"]?.networks == [])
    }

    @Test("サービスの networks はリストなら書いた順に、マップなら名前順に並べ、aliases を読む")
    func parsesServiceNetworks() throws {
        let project = try ComposeParser.parse("""
            services:
              listed:
                image: alpine
                networks: [front, back]
              mapped:
                image: alpine
                networks:
                  front:
                    aliases: [api, api-v1]
                  back:
            """)

        #expect(project.services["listed"]?.networks == [ServiceNetwork(name: "front"), ServiceNetwork(name: "back")])
        #expect(project.services["mapped"]?.networks == [
            ServiceNetwork(name: "back"),
            ServiceNetwork(name: "front", aliases: ["api", "api-v1"]),
        ])
    }
}
