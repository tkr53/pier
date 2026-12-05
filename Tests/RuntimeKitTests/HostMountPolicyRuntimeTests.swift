import Testing
@testable import RuntimeKit

@Suite("HostMountPolicyRuntime")
struct HostMountPolicyRuntimeTests {
    @Test("ホストのパスをマウントするコンテナは作成前に拒否する")
    func rejectsHostPathMounts() async throws {
        let base = InMemoryContainerRuntime()
        let runtime = HostMountPolicyRuntime(base: base)
        let spec = ContainerSpec(id: "x", image: "alpine", volumes: [VolumeMount(source: .hostPath("/Users/me/.ssh"), target: "/keys")])

        await #expect(throws: ContainerRuntimeError.hostMountNotAllowed("/Users/me/.ssh")) {
            try await runtime.create(spec)
        }
        #expect(try await base.list().isEmpty)
    }

    @Test("名前付きと匿名のボリュームは通す")
    func allowsManagedVolumes() async throws {
        let base = InMemoryContainerRuntime()
        let spec = ContainerSpec(id: "x", image: "alpine", volumes: [
            VolumeMount(source: .named("p_cache"), target: "/cache"),
            VolumeMount(source: .anonymous, target: "/tmp/s"),
        ])

        try await HostMountPolicyRuntime(base: base).create(spec)

        #expect(try await base.list().map(\.id) == ["x"])
    }
}
