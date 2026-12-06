import Darwin
import Foundation

public enum HostPath {
    /// stat はシンボリックリンクをたどるので、/var/run/docker.sock のようなリンク経由のソケットも見分けられる。
    public static func isUnixSocket(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFSOCK
    }

    /// 途中のディレクトリも含めてシンボリックリンクを解決する。解決できなければ元のパスを返す。
    public static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension ComposeProject {
    /// apple/container はマウント元が UNIX ソケットならホストからコンテナへ転送するが、
    /// その判定はシンボリックリンクをたどらない。/var/run/docker.sock のようなリンクのままだと
    /// 通常のファイル共有として扱われて VM のマウントに失敗するため、実体のパスに置き換える。
    public func resolvingSocketMounts(
        isSocket: (String) -> Bool = HostPath.isUnixSocket,
        realPath: (String) -> String = HostPath.realPath
    ) -> ComposeProject {
        var resolved = self
        for (name, service) in services {
            resolved.services[name]?.volumes = service.volumes.map { volume in
                guard case .hostPath(let path) = volume.source, isSocket(path) else { return volume }
                var copy = volume
                copy.source = .hostPath(realPath(path))
                return copy
            }
        }
        return resolved
    }
}
