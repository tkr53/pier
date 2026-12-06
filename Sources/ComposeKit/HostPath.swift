import Darwin

public enum HostPath {
    /// stat はシンボリックリンクをたどるので、/var/run/docker.sock のようなリンク経由のソケットも見分けられる。
    public static func isUnixSocket(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFSOCK
    }
}

public struct UnsupportedSocketMount: Error, Equatable, CustomStringConvertible {
    public let service: String
    public let path: String

    public var description: String {
        "サービス \(service) が UNIX ソケット \(path) をマウントしようとしています。apple/container はソケットを VM の中へ共有できないため、このボリュームを外してください（Docker デーモンへの接続を前提にしたサービスは動きません）"
    }
}

extension ComposeProject {
    /// 起動の途中で VM のマウントエラーになる前に、原因が分かる形で止める。
    public func validateNoSocketMounts(isSocket: (String) -> Bool = HostPath.isUnixSocket) throws {
        for name in services.keys.sorted() {
            for volume in services[name]?.volumes ?? [] {
                guard case .hostPath(let path) = volume.source, isSocket(path) else { continue }
                throw UnsupportedSocketMount(service: name, path: path)
            }
        }
    }
}
