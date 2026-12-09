import Testing
@testable import RuntimeKit

@Suite("InMemoryContainerRuntime のネットワーク")
struct InMemoryNetworkTests {
    @Test("指定したネットワークにつなぎ、動いている間はネットワークごとに IP を持つ")
    func assignsAddressPerNetwork() async throws {
        let runtime = InMemoryContainerRuntime()
        var spec = ContainerSpec(id: "shop-api", image: "api")
        spec.networkNames = ["shop_front", "shop_back"]
        try await runtime.create(spec)
        try await runtime.start(id: "shop-api")

        let summary = try #require(await runtime.list().first)

        #expect(summary.networkNames == ["shop_front", "shop_back"])
        #expect(Set(summary.ipv4AddressesByNetwork.keys) == ["shop_front", "shop_back"])
        #expect(summary.ipv4Address == summary.ipv4AddressesByNetwork["shop_front"])

        try await runtime.stop(id: "shop-api")
        #expect(await runtime.list().first?.ipv4AddressesByNetwork.isEmpty == true)
    }

    @Test("ネットワークを指定しなければ default につなぐ")
    func defaultsToDefaultNetwork() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-db", image: "postgres"))
        try await runtime.start(id: "shop-db")

        let summary = try #require(await runtime.list().first)

        #expect(summary.networkNames == [NetworkSummary.defaultName])
        #expect(summary.ipv4AddressesByNetwork[NetworkSummary.defaultName] == summary.ipv4Address)
    }
}
