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

    @Test("つなぐネットワークを指定したら順に --network を付け、別名は最初のネットワークにだけ付ける")
    func attachesNamedNetworks() {
        var spec = ContainerSpec(id: "shop-api", image: "api")
        spec.networkNames = ["shop_front", "shop_back"]
        spec.networkAliases = ["api.shop.pier"]

        let arguments = XPCContainerRuntime.managementArguments(for: spec).joined(separator: " ")

        // apple/container は同じ別名を 2 つのネットワークに付けると起動を拒否する
        #expect(arguments.contains("--network shop_front,alias=api.shop.pier --network shop_back"))
        #expect(!arguments.contains("default"))
    }

    @Test("ネットワークなしのコンテナには別名を付けない")
    func skipsAliasesWithoutNetwork() {
        var spec = ContainerSpec(id: "sandbox-1", image: "alpine", isNetworkEnabled: false)
        spec.networkAliases = ["x.y.pier"]

        let arguments = XPCContainerRuntime.managementArguments(for: spec)

        #expect(arguments.joined(separator: " ").contains("--network none"))
        #expect(!arguments.contains { $0.contains("alias=") })
    }

    @Test("user を指定したときだけ --user を付け、指定しなければイメージの USER に任せる")
    func addsUserOnlyWhenSpecified() {
        var spec = ContainerSpec(id: "logs-loki-volume-init", image: "grafana/loki:3.4.0")
        #expect(!XPCContainerRuntime.processArguments(for: spec).contains("--user"))

        spec.user = "0"
        #expect(XPCContainerRuntime.processArguments(for: spec).joined(separator: " ").contains("--user 0"))
    }
}
