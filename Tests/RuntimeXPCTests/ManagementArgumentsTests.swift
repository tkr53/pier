import RuntimeKit
import Testing
@testable import RuntimeXPC

@Suite("管理用の引数")
struct ManagementArgumentsTests {
    @Test("別名は既定ネットワークへの接続に付け、検索ドメインは --dns-search にする")
    func addsAliasesAndSearchDomains() {
        var spec = ContainerSpec(id: "shop-db", image: "postgres")
        spec.networkAliases = ["db.shop.pier"]
        spec.dnsSearchDomains = ["shop.pier"]

        let arguments = XPCContainerRuntime.managementArguments(for: spec)

        #expect(arguments.joined(separator: " ").contains("--network default,alias=db.shop.pier"))
        #expect(arguments.joined(separator: " ").contains("--dns-search shop.pier"))
    }

    @Test("ネットワークなしのコンテナには別名を付けない")
    func skipsAliasesWithoutNetwork() {
        var spec = ContainerSpec(id: "sandbox-1", image: "alpine", isNetworkEnabled: false)
        spec.networkAliases = ["x.y.pier"]

        let arguments = XPCContainerRuntime.managementArguments(for: spec)

        #expect(arguments.joined(separator: " ").contains("--network none"))
        #expect(!arguments.contains { $0.contains("alias=") })
    }
}
