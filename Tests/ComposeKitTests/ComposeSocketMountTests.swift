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

    @Test("ソケットをマウントするサービスがあれば、起動前にサービスとパスを示してエラーにする")
    func rejectsSocketMounts() throws {
        let project = try ComposeParser.parse("""
            services:
              promtail:
                image: grafana/promtail
                volumes: ["/var/run/docker.sock:/var/run/docker.sock:ro", "./config:/etc/promtail:ro"]
              web:
                image: nginx
                volumes: ["./html:/usr/share/nginx/html"]
            """).resolvingHostPaths(relativeTo: URL(fileURLWithPath: "/work"))

        #expect(throws: UnsupportedSocketMount(service: "promtail", path: "/var/run/docker.sock")) {
            try project.validateNoSocketMounts(isSocket: { $0 == "/var/run/docker.sock" })
        }
        #expect(throws: Never.self) { try project.validateNoSocketMounts(isSocket: { _ in false }) }
    }
}
