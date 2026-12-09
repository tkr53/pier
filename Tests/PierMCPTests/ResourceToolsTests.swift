import Foundation
import MCP
import RuntimeKit
import Testing
@testable import PierMCP

@Suite("ボリュームとネットワークの一覧ツール")
struct ResourceToolsTests {
    private let runtime = InMemoryContainerRuntime()
    private let resources = InMemoryResourceRuntime()

    @Test("list_volumes は名前・使っているコンテナを構造化して返す")
    func listsVolumes() async throws {
        try await resources.createVolume(name: "shop_db", labels: [:])
        try await runtime.create(ContainerSpec(id: "shop-db", image: "postgres", volumes: [VolumeMount(source: .named("shop_db"), target: "/data")]))
        let toolbox = PierToolbox(runtime: runtime, resources: resources)

        let result = await toolbox.call(name: "list_volumes", arguments: nil)

        #expect(result.isError != true)
        let volume = try #require(result.structuredContent?.objectValue?["volumes"]?.arrayValue?.first?.objectValue)
        #expect(volume["name"]?.stringValue == "shop_db")
        #expect(volume["used_by"]?.arrayValue?.compactMap(\.stringValue) == ["shop-db"])
    }

    @Test("list_volumes は割り当て上限とは別に、実際の使用量を返す")
    func listsVolumeUsage() async throws {
        let summary = VolumeSummary(name: "shop_db", createdAt: Date(), capacityBytes: 512 << 30, usedBytes: 80 << 20)
        let toolbox = PierToolbox(runtime: runtime, resources: FixedVolumesResourceRuntime(volumes: [summary]))

        let result = await toolbox.call(name: "list_volumes", arguments: nil)

        let volume = try #require(result.structuredContent?.objectValue?["volumes"]?.arrayValue?.first?.objectValue)
        #expect(volume["used_bytes"]?.intValue == 80 << 20)
        #expect(volume["capacity_bytes"]?.intValue == 512 << 30)
    }

    @Test("list_networks はサブネットと組み込みかどうかを返す")
    func listsNetworks() async throws {
        let toolbox = PierToolbox(runtime: runtime, resources: resources)

        let result = await toolbox.call(name: "list_networks", arguments: nil)

        let network = try #require(result.structuredContent?.objectValue?["networks"]?.arrayValue?.first?.objectValue)
        #expect(network["name"]?.stringValue == "default")
        #expect(network["subnet"]?.stringValue == "192.168.64.0/24")
        #expect(network["builtin"]?.boolValue == true)
    }

    @Test("どちらも読み取り専用で、資源を渡さなければエラーを返す")
    func readOnlyAndRequiresResources() async throws {
        let tools = Dictionary(uniqueKeysWithValues: PierToolbox(runtime: runtime).tools.map { ($0.name, $0) })
        #expect(tools["list_volumes"]?.annotations.readOnlyHint == true)
        #expect(tools["list_networks"]?.annotations.readOnlyHint == true)

        let result = await PierToolbox(runtime: runtime).call(name: "list_volumes", arguments: nil)
        #expect(result.isError == true)
    }
}

private struct FixedVolumesResourceRuntime: ResourceRuntime {
    let volumes: [VolumeSummary]

    func listVolumes() async throws -> [VolumeSummary] { volumes }
    func createVolume(name: String, labels: [String: String]) async throws {}
    func deleteVolume(name: String) async throws {}
    func listNetworks() async throws -> [NetworkSummary] { [] }
    func createNetwork(name: String, subnet: String?, isInternal: Bool, labels: [String: String]) async throws {}
    func deleteNetwork(name: String) async throws {}
}
