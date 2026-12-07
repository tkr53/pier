import Foundation
import MCP
import PierCore
import RuntimeKit

enum ResourceToolCatalog {
    static let listVolumes = "list_volumes"
    static let listNetworks = "list_networks"
    static let names: Set<String> = [listVolumes, listNetworks]

    /// 作成と削除はデータを失う操作なので、エージェントには一覧だけを渡す。
    static let all: [Tool] = [
        Tool(
            name: listVolumes,
            description: "List named volumes with the containers that mount them. Compose named volumes are called <project>_<name>.",
            inputSchema: .object(["type": "object", "properties": .object([:])]),
            annotations: .init(title: "List volumes", readOnlyHint: true)
        ),
        Tool(
            name: listNetworks,
            description: "List networks with their IPv4 subnet and the containers attached to them. Compose services all use the built-in \"default\" network.",
            inputSchema: .object(["type": "object", "properties": .object([:])]),
            annotations: .init(title: "List networks", readOnlyHint: true)
        ),
    ]
}

struct VolumeItem: Codable {
    let name: String
    let usedBy: [String]
    let capacityBytes: UInt64?
    let usedBytes: UInt64?
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case name
        case usedBy = "used_by"
        case capacityBytes = "capacity_bytes"
        case usedBytes = "used_bytes"
        case createdAt = "created_at"
    }

    init(_ info: VolumeInfo) {
        name = info.name
        usedBy = info.usedBy
        capacityBytes = info.summary.capacityBytes
        usedBytes = info.summary.usedBytes
        createdAt = info.summary.createdAt.formatted(.iso8601)
    }
}

struct NetworkItem: Codable {
    let name: String
    let subnet: String?
    let gateway: String?
    let builtin: Bool
    let usedBy: [String]

    enum CodingKeys: String, CodingKey {
        case name, subnet, gateway, builtin
        case usedBy = "used_by"
    }

    init(_ info: NetworkInfo) {
        name = info.name
        subnet = info.summary.ipv4Subnet
        gateway = info.summary.ipv4Gateway
        builtin = info.summary.isBuiltin
        usedBy = info.usedBy
    }
}

struct VolumeList: Codable { let volumes: [VolumeItem] }
struct NetworkList: Codable { let networks: [NetworkItem] }

extension PierToolbox {
    func callResourceTool(name: String) async throws -> CallTool.Result {
        guard let resources else { throw ToolFailure("Volume and network information is not available in this server.") }
        let manager = ResourceManager(resources: resources, containers: runtime)
        switch name {
        case ResourceToolCatalog.listVolumes:
            let volumes = try await manager.volumes().map(VolumeItem.init)
            let summary = volumes.isEmpty ? "No volumes." : volumes.map { "\($0.name)\t\(Self.usage($0.usedBy))" }.joined(separator: "\n")
            return try structuredResult(VolumeList(volumes: volumes), summary: summary)
        default:
            let networks = try await manager.networks().map(NetworkItem.init)
            let summary = networks.map { "\($0.name)\t\($0.subnet ?? "-")\t\(Self.usage($0.usedBy))" }.joined(separator: "\n")
            return try structuredResult(NetworkList(networks: networks), summary: summary)
        }
    }

    private static func usage(_ containers: [String]) -> String {
        containers.isEmpty ? "unused" : containers.joined(separator: ",")
    }
}
