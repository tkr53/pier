import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("SandboxManager")
struct SandboxManagerTests {
    @Test("作成したサンドボックスは既定でネットワークを持たず、待機プロセスで起動している")
    func createsOfflineRunningSandbox() async throws {
        let runtime = InMemoryContainerRuntime()

        let sandbox = try await SandboxManager(runtime: runtime).create()

        let spec = try #require(await runtime.spec(for: sandbox.id))
        #expect(sandbox.id.hasPrefix("sandbox-"))
        #expect(spec.image == SandboxManager.defaultImage)
        #expect(spec.isNetworkEnabled == false)
        #expect(spec.labels[SandboxLabel.sandbox] == "true")
        #expect(spec.entrypoint != nil)
        #expect(try await runtime.list().first?.status == .running)
    }

    @Test("ネットワークは作成時に明示したときだけ有効にする")
    func enablesNetworkOnlyWhenRequested() async throws {
        let runtime = InMemoryContainerRuntime()

        let sandbox = try await SandboxManager(runtime: runtime).create(image: "python:3.13-alpine", isNetworkEnabled: true)

        let spec = try #require(await runtime.spec(for: sandbox.id))
        #expect(spec.isNetworkEnabled == true)
        #expect(spec.image == "python:3.13-alpine")
    }

    @Test("許可リストにないレジストリのイメージは取得前に拒否する", arguments: [
        ("evil.example/leak-secret:latest", "evil.example"),
        ("ghcr.io/someone/tool", "ghcr.io"),
        ("localhost:5000/img", "localhost:5000"),
    ])
    func rejectsImageFromUnlistedRegistry(image: String, registry: String) async throws {
        let runtime = InMemoryContainerRuntime()

        await #expect(throws: SandboxError.registryNotAllowed(registry)) {
            try await SandboxManager(runtime: runtime).create(image: image)
        }
        #expect(try await runtime.list().isEmpty)
    }

    @Test("レジストリを省略したイメージはdocker.ioとして扱い、許可リストは差し替えられる")
    func resolvesDefaultRegistryAndCustomAllowList() async throws {
        let runtime = InMemoryContainerRuntime()

        _ = try await SandboxManager(runtime: runtime).create(image: "python:3.13-alpine")
        _ = try await SandboxManager(runtime: runtime, allowedRegistries: ["ghcr.io"]).create(image: "ghcr.io/someone/tool")

        #expect(try await runtime.list().count == 2)
    }

    @Test("execはサンドボックス内でコマンドを実行し、結果を返す")
    func execRunsCommandInSandbox() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, command in ExecResult(exitCode: 0, stdout: command.joined(separator: " ")) }
        let manager = SandboxManager(runtime: runtime)
        let sandbox = try await manager.create()

        let result = try await manager.exec(id: sandbox.id, command: ["echo", "hi"])

        #expect(result == ExecResult(exitCode: 0, stdout: "echo hi"))
        #expect(await runtime.lastExecTimeout == SandboxManager.defaultExecTimeout)
    }

    @Test("execのタイムアウトは上限に丸める")
    func clampsExecTimeout() async throws {
        let runtime = InMemoryContainerRuntime()
        let manager = SandboxManager(runtime: runtime)
        let sandbox = try await manager.create()

        _ = try await manager.exec(id: sandbox.id, command: ["true"], timeout: .seconds(99_999))

        #expect(await runtime.lastExecTimeout == SandboxManager.maxExecTimeout)
    }

    @Test("空のコマンドは実行前にエラーになる")
    func rejectsEmptyCommand() async throws {
        let manager = SandboxManager(runtime: InMemoryContainerRuntime())
        let sandbox = try await manager.create()

        await #expect(throws: SandboxError.emptyCommand) {
            try await manager.exec(id: sandbox.id, command: [])
        }
    }

    @Test("サンドボックス以外のコンテナにはexec・ファイル操作・破棄ができない")
    func refusesNonSandboxContainers() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-db", image: "postgres"))
        try await runtime.start(id: "shop-db")
        let manager = SandboxManager(runtime: runtime)

        await #expect(throws: SandboxError.notASandbox(id: "shop-db")) {
            try await manager.exec(id: "shop-db", command: ["rm", "-rf", "/"])
        }
        await #expect(throws: SandboxError.notASandbox(id: "shop-db")) {
            try await manager.writeFile(id: "shop-db", path: "/tmp/x", contents: Data())
        }
        await #expect(throws: SandboxError.notASandbox(id: "shop-db")) {
            try await manager.destroy(id: "shop-db")
        }
        #expect(try await runtime.list().map(\.id) == ["shop-db"])
    }

    @Test("書き込んだファイルを読み出せる")
    func writesAndReadsFile() async throws {
        let manager = SandboxManager(runtime: InMemoryContainerRuntime())
        let sandbox = try await manager.create()

        try await manager.writeFile(id: sandbox.id, path: "/work/main.py", contents: Data("print(1)".utf8))
        let contents = try await manager.readFile(id: sandbox.id, path: "/work/main.py")

        #expect(contents == Data("print(1)".utf8))
    }

    @Test("上限を超えるファイルの書き込みはエラーになる")
    func rejectsOversizedWrite() async throws {
        let manager = SandboxManager(runtime: InMemoryContainerRuntime())
        let sandbox = try await manager.create()
        let oversized = Data(count: SandboxManager.maxFileBytes + 1)

        await #expect(throws: SandboxError.fileTooLarge(limit: SandboxManager.maxFileBytes)) {
            try await manager.writeFile(id: sandbox.id, path: "/tmp/big", contents: oversized)
        }
    }

    @Test("相対パスはエラーになる")
    func rejectsRelativePath() async throws {
        let manager = SandboxManager(runtime: InMemoryContainerRuntime())
        let sandbox = try await manager.create()

        await #expect(throws: SandboxError.relativePath("main.py")) {
            try await manager.writeFile(id: sandbox.id, path: "main.py", contents: Data())
        }
    }

    @Test("listはサンドボックスだけを返し、destroyで消える")
    func listsAndDestroysSandboxes() async throws {
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-web", image: "nginx"))
        let manager = SandboxManager(runtime: runtime)
        let sandbox = try await manager.create()

        #expect(try await manager.list().map(\.id) == [sandbox.id])

        try await manager.destroy(id: sandbox.id)

        #expect(try await manager.list().isEmpty)
        #expect(try await runtime.list().map(\.id) == ["shop-web"])
    }
}
