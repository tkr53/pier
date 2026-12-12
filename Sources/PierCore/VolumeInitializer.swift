import Foundation
import RuntimeKit

/// Docker は空の名前付きボリュームへ、イメージ内の同じパスの中身を所有者ごとコピーする。apple/container はしないため、
/// root 以外で動くイメージ（Grafana、Loki など）がデータディレクトリに書けない。Pier が今作ったボリュームにだけ同じことをする。
/// 既存のボリュームは中身を壊さないよう触らない。
struct VolumeInitializer: Sendable {
    static let helperSuffix = "-volume-init"
    static let mountPrefix = "/pier-volume-"
    static let copyTimeout: Duration = .seconds(300)
    private static let shell = "/bin/sh"
    private static let keepAliveArguments = ["-c", "trap 'exit 0' TERM INT; while :; do sleep 3600 & wait $!; done"]
    /// $1 がボリューム、$2 がイメージ内のパス。イメージにそのパスがなければ Docker と同じくコピーしない（ルートは root のまま）。
    // ext4 のボリュームには lost+found があり、postgres や MySQL は空でないディレクトリの初期化を拒む。
    // Docker と同じく空にするため、空のときだけ消す（e2fsck は必要になれば作り直す）。消せなくても初期化は続ける
    private static let copyScript = #"rmdir "$1"/lost+found 2>/dev/null; if [ -d "$2" ]; then cp -a "$2"/. "$1"/ && chown "$(stat -c %u:%g "$2")" "$1" && chmod "$(stat -c %a "$2")" "$1"; fi"#

    let runtime: any ContainerRuntime
    let resources: any ResourceRuntime

    func initializeNewVolumes(for spec: ContainerSpec, onEvent: @escaping ComposeOrchestrator.EventHandler) async throws {
        let existing = Set(try await resources.listVolumes().map(\.name))
        let newVolumes = spec.volumes.compactMap { mount -> (name: String, target: String)? in
            guard case .named(let name) = mount.source, !existing.contains(name) else { return nil }
            return (name, mount.target)
        }
        guard !newVolumes.isEmpty else { return }

        var labels: [String: String] = [:]
        labels[ComposeLabel.project] = spec.labels[ComposeLabel.project]
        labels[ComposeLabel.owner] = spec.labels[ComposeLabel.owner]
        for volume in newVolumes {
            try await resources.createVolume(name: volume.name, labels: labels)
        }

        let helper = helperSpec(for: spec, volumes: newVolumes.map(\.name))
        do {
            try await runtime.create(helper)
        } catch {
            // シェルのないイメージなどでは使い捨てコンテナを作れない。ボリュームは空のまま、サービスの起動は続ける
            for volume in newVolumes {
                await onEvent(.volumeInitializationFailed(volume: volume.name, reason: String(describing: error)))
            }
            return
        }
        do {
            try await runtime.start(id: helper.id)
            for (index, volume) in newVolumes.enumerated() {
                await onEvent(await copy(from: volume.target, into: Self.mountPrefix + String(index), volume: volume.name, helperID: helper.id))
            }
        } catch {
            for volume in newVolumes {
                await onEvent(.volumeInitializationFailed(volume: volume.name, reason: String(describing: error)))
            }
        }
        // 使い捨てコンテナが残るとボリュームがつながったままになり、サービスが起動できない。消せなければ止める
        try await removeHelper(id: helper.id)
    }

    private func helperSpec(for spec: ContainerSpec, volumes: [String]) -> ContainerSpec {
        var helper = ContainerSpec(
            id: spec.id + Self.helperSuffix,
            image: spec.image,
            entrypoint: Self.shell,
            arguments: Self.keepAliveArguments,
            isNetworkEnabled: false,
            volumes: volumes.enumerated().map { VolumeMount(source: .named($1), target: Self.mountPrefix + String($0)) }
        )
        // 所有者を変えるには root が要る。イメージの USER が root 以外でも root で動かす
        helper.user = "0"
        return helper
    }

    private func copy(from imagePath: String, into mountPath: String, volume: String, helperID: String) async -> ComposeEvent {
        do {
            let result = try await runtime.exec(id: helperID, command: [Self.shell, "-c", Self.copyScript, "sh", mountPath, imagePath], timeout: Self.copyTimeout)
            if result.exitCode == 0 && !result.isTimedOut {
                return .volumeInitialized(volume: volume)
            }
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = result.isTimedOut ? "timed out" : (stderr.isEmpty ? "exit code \(result.exitCode)" : stderr)
            return .volumeInitializationFailed(volume: volume, reason: reason)
        } catch {
            return .volumeInitializationFailed(volume: volume, reason: String(describing: error))
        }
    }

    private func removeHelper(id: String) async throws {
        if try await runtime.list().first(where: { $0.id == id })?.status == .running {
            try await runtime.stop(id: id)
        }
        try await runtime.delete(id: id)
    }
}
