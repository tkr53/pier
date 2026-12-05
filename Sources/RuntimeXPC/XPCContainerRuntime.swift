import ArgumentParser
import Foundation
import ContainerAPIClient
import ContainerResource
import Logging
import RuntimeKit

/// apple/containerのデーモンとXPCで直接通信する実装。
/// 設定の組み立ては本家CLIの `container run` と同じ `Utility.containerConfigFromFlags` に委ね、ポートやラベルの解釈を本家と一致させる。
public struct XPCContainerRuntime: ContainerRuntime {
    private let client = ContainerClient()
    private let log = Logger(label: "pier.runtime.xpc")

    public init() {}

    public func list() async throws -> [ContainerSummary] {
        try await client.list().map { snapshot in
            ContainerSummary(
                id: snapshot.id,
                image: snapshot.configuration.image.reference,
                status: RuntimeKit.ContainerStatus(snapshot.status),
                labels: snapshot.configuration.labels
            )
        }
    }

    public func create(_ spec: ContainerSpec) async throws {
        let systemConfig = try await ClientHealthCheck.loadContainerSystemConfig()
        let (configuration, kernel, initImage) = try await Utility.containerConfigFromFlags(
            id: spec.id,
            image: spec.image,
            arguments: [],
            process: try Flags.Process.parse(Self.processArguments(for: spec)),
            management: try Flags.Management.parse(Self.managementArguments(for: spec)),
            resource: try Flags.Resource.parse([]),
            registry: try Flags.Registry.parse([]),
            imageFetch: try Flags.ImageFetch.parse([]),
            containerSystemConfig: systemConfig,
            progressUpdate: { _ in },
            log: log
        )
        try await client.create(configuration: configuration, kernel: kernel, initImage: initImage)
    }

    public func start(id: String) async throws {
        let io = try ProcessIO.create(tty: false, interactive: false, detach: true)
        defer { try? io.close() }
        let process = try await client.bootstrap(id: id, stdio: io.stdio)
        try await process.start()
        try io.closeAfterStart()
    }

    public func stop(id: String) async throws {
        try await client.stop(id: id)
    }

    public func delete(id: String) async throws {
        try await client.delete(id: id)
    }

    public func logs(id: String, tailLines: Int) async throws -> [String] {
        // logs(id:) は [コンテナのstdio, ブートログ] を返す
        guard let stdioLog = try await client.logs(id: id).first,
              let data = try stdioLog.readToEnd() else { return [] }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        return Array(lines.suffix(tailLines))
    }

    static func processArguments(for spec: ContainerSpec) -> [String] {
        spec.environment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
    }

    static func managementArguments(for spec: ContainerSpec) -> [String] {
        ["--name", spec.id]
            + spec.ports.flatMap { ["--publish", $0] }
            + spec.labels.sorted { $0.key < $1.key }.flatMap { ["--label", "\($0.key)=\($0.value)"] }
    }
}

extension RuntimeKit.ContainerStatus {
    init(_ status: RuntimeStatus) {
        switch status {
        case .running: self = .running
        case .stopped: self = .stopped
        case .stopping: self = .stopping
        case .unknown: self = .unknown
        }
    }
}
