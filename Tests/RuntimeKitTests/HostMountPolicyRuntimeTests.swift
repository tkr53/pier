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

    @Test("区切り文字を含むマウント先やボリューム名はホストのマウントに化けうるので拒否する", arguments: [
        VolumeMount(source: .anonymous, target: "/Users/me/.ssh:/keys"),
        VolumeMount(source: .named("p_x:/etc"), target: "/data"),
        VolumeMount(source: .named("p_x"), target: "/data,ro"),
        VolumeMount(source: .named("../x"), target: "/data"),
    ])
    func rejectsSeparatorsInVolumeFields(_ mount: VolumeMount) async throws {
        let base = InMemoryContainerRuntime()

        await #expect(throws: ContainerRuntimeError.self) {
            try await HostMountPolicyRuntime(base: base).create(ContainerSpec(id: "x", image: "alpine", volumes: [mount]))
        }
        #expect(try await base.list().isEmpty)
    }
}
