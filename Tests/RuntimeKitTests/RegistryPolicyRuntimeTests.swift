import Foundation
import Testing
@testable import RuntimeKit

@Suite("RegistryPolicyRuntime")
struct RegistryPolicyRuntimeTests {
    struct PrefixResolver: RegistryResolver {
        struct Unparseable: Error {}
        func registry(of image: String) throws -> String {
            guard !image.contains(" ") else { throw Unparseable() }
            return image.contains("/") ? String(image.split(separator: "/")[0]) : "docker.io"
        }
    }

    @Test("許可されたレジストリのイメージはそのまま作成する")
    func allowsListedRegistry() async throws {
        let base = InMemoryContainerRuntime()
        let runtime = RegistryPolicyRuntime(base: base, allowedRegistries: ["docker.io"], resolver: PrefixResolver())

        try await runtime.create(ContainerSpec(id: "web", image: "nginx"))

        #expect(try await base.list().map(\.id) == ["web"])
    }

    @Test("許可されていないレジストリは作成前に拒否する")
    func rejectsUnlistedRegistry() async throws {
        let base = InMemoryContainerRuntime()
        let runtime = RegistryPolicyRuntime(base: base, allowedRegistries: ["docker.io"], resolver: PrefixResolver())

        await #expect(throws: ContainerRuntimeError.registryNotAllowed("evil.example")) {
            try await runtime.create(ContainerSpec(id: "x", image: "evil.example/leak"))
        }
        #expect(try await base.list().isEmpty)
    }

    @Test("解釈できない参照は作成せずにエラーにする")
    func rejectsUnparseableReference() async throws {
        let base = InMemoryContainerRuntime()
        let runtime = RegistryPolicyRuntime(base: base, allowedRegistries: ["docker.io"], resolver: PrefixResolver())

        await #expect(throws: PrefixResolver.Unparseable.self) {
            try await runtime.create(ContainerSpec(id: "x", image: "bad ref"))
        }
        #expect(try await base.list().isEmpty)
    }
}
