import Darwin
import Foundation
import Testing
@testable import ComposeKit

@Suite("UNIX ソケットのマウント")
struct ComposeSocketMountTests {
    private func makeSocket(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8.prefix(buffer.count - 1))
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(result == 0)
        return descriptor
    }

    @Test("シンボリックリンクの先がソケットでも見分け、通常のファイルはソケットとみなさない")
    func detectsUnixSocketThroughSymlink() throws {
        // sun_path は 104 バイトまでなので、長くなりがちな一時ディレクトリではなく /tmp を使う
        let directory = "/tmp/pier-sock-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/real.sock"
        let descriptor = try makeSocket(at: socketPath)
        defer { close(descriptor) }
        try FileManager.default.createSymbolicLink(atPath: directory + "/link.sock", withDestinationPath: socketPath)
        FileManager.default.createFile(atPath: directory + "/plain", contents: Data())

        #expect(HostPath.isUnixSocket(socketPath))
        #expect(HostPath.isUnixSocket(directory + "/link.sock"))
        #expect(!HostPath.isUnixSocket(directory + "/plain"))
        #expect(!HostPath.isUnixSocket(directory + "/missing"))
    }

    @Test("ソケットのマウント元だけを実体のパスに置き換え、読み取り専用やマウント先、ほかのボリュームは変えない")
    func resolvesSocketMountsToRealPath() throws {
        let project = try ComposeParser.parse("""
            services:
              promtail:
                image: grafana/promtail
                volumes: ["/var/run/docker.sock:/var/run/docker.sock:ro", "./config:/etc/promtail:ro", "data:/data"]
            """).resolvingHostPaths(relativeTo: URL(fileURLWithPath: "/work"))

        let resolved = project.resolvingSocketMounts(
            isSocket: { $0 == "/var/run/docker.sock" },
            realPath: { $0 == "/var/run/docker.sock" ? "/Users/me/.docker/run/docker.sock" : "/unexpected" }
        )

        let volumes = try #require(resolved.services["promtail"]?.volumes)
        #expect(volumes.map(\.source) == [.hostPath("/Users/me/.docker/run/docker.sock"), .hostPath("/work/config"), .named("data")])
        #expect(volumes.map(\.target) == ["/var/run/docker.sock", "/etc/promtail", "/data"])
        #expect(volumes.map(\.isReadOnly) == [true, true, false])
    }

    @Test("既定では実際のファイルシステムでシンボリックリンクをたどる")
    func resolvesRealSymlink() throws {
        let directory = "/tmp/pier-sock-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let descriptor = try makeSocket(at: directory + "/real.sock")
        defer { close(descriptor) }
        try FileManager.default.createSymbolicLink(atPath: directory + "/link.sock", withDestinationPath: directory + "/real.sock")
        let project = try ComposeParser.parse("""
            services:
              agent:
                image: docker
                volumes: ["\(directory)/link.sock:/var/run/docker.sock"]
            """)

        let source = project.resolvingSocketMounts().services["agent"]?.volumes.first?.source

        // macOS の /tmp 自体も /private/tmp へのリンクなので、途中のリンクも解決される
        #expect(source == .hostPath("/private" + directory + "/real.sock"))
    }
}
