import ContainerAPIClient
import ContainerizationOCI
import RuntimeKit

/// apple/container が実際に取得するときと同じ規則でレジストリを求める（ClientImage.normalizeReference と同じ手順）。
/// レジストリを省略した参照には docker.io ではなく、システム設定の既定レジストリが補われる点に注意。
public struct XPCRegistryResolver: RegistryResolver {
    public init() {}

    /// 取得側は docker.io を registry-1.docker.io に読み替えるため、許可リストも同じ規則で正規化しないと一致しない。
    public static func canonicalRegistry(_ registry: String) -> String {
        Reference.resolveDomain(domain: registry)
    }

    public func registry(of image: String) async throws -> String {
        let reference = try Reference.parse(image)
        if let domain = reference.resolvedDomain {
            return domain
        }
        let defaultRegistry = try await ClientHealthCheck.loadContainerSystemConfig().registry.domain
        return Reference.resolveDomain(domain: defaultRegistry)
    }
}
