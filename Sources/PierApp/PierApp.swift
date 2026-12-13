import AppKit
import PierCore
import PierDashboard
import RuntimeKit
import RuntimeXPC
import SwiftUI

enum SettingsKey {
    static let startsContainerSystemAtLaunch = "startsContainerSystemAtLaunch"
}

@main
struct PierApp: App {
    private static let pollingInterval = Duration.seconds(2)

    @State private var model: DashboardModel
    @State private var notifier: ApprovalNotifier

    init() {
        // Info.plist を持たない SwiftPM 実行ファイルは既定で背景アプリ扱いになり、Dock もメニューも出ないため
        NSApplication.shared.setActivationPolicy(.regular)
        let runtime = ActivityRecordingRuntime(base: XPCContainerRuntime(), log: FileActivityLog(), actor: .gui)
        let resources = ActivityRecordingResourceRuntime(base: XPCResourceRuntime(), log: FileActivityLog(), actor: .gui)
        let model = DashboardModel(runtime: runtime, activityLog: FileActivityLog(), approvals: FileApprovalChannel(), resources: resources)
        _model = State(initialValue: model)
        let notifier = ApprovalNotifier(model: model)
        _notifier = State(initialValue: notifier)
        UserDefaults.standard.register(defaults: [SettingsKey.startsContainerSystemAtLaunch: true])
        if UserDefaults.standard.bool(forKey: SettingsKey.startsContainerSystemAtLaunch) {
            Task { await Self.startContainerSystem() }
        }
        // ウィンドウを閉じてもメニューバーの表示を最新に保つため、ポーリングは画面ではなくアプリに持たせる
        Task { @MainActor in
            while !Task.isCancelled {
                await model.refresh()
                notifier.update()
                do {
                    try await Task.sleep(for: Self.pollingInterval)
                } catch {
                    break
                }
            }
        }
    }

    var body: some Scene {
        Window("Pier", id: WindowID.main) {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { NSApplication.shared.activate() }
                .background(MainWindowOpenerBridge(notifier: notifier))
        }
        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            // 承認待ちがあるときはアイコンを変えて、エージェントが止まって待っていることに気づけるようにする
            Label("\(model.groups.runningCount)", systemImage: model.pendingApprovals.isEmpty ? "shippingbox" : "exclamationmark.shield.fill")
                .labelStyle(.titleAndIcon)
        }
        .menuBarExtraStyle(.window)
        Settings {
            SettingsView().environment(notifier)
        }
    }
}

extension PierApp {
    /// 起動を待たずにポーリングを始めても、XPC の接続は失敗のあとに作り直されるので、起動が済めば表示は回復する。
    private static func startContainerSystem() async {
        do {
            _ = try await ContainerSystemStarter().startIfNeeded()
        } catch {
            FileHandle.standardError.write(Data("pier: could not start apple/container: \(error)\n".utf8))
        }
    }
}

/// 通知から閉じたメインウィンドウを開き直せるよう、openWindow を通知側に渡す。
private struct MainWindowOpenerBridge: View {
    let notifier: ApprovalNotifier
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            notifier.openMainWindow = { openWindow(id: WindowID.main) }
        }
    }
}

enum WindowID {
    static let main = "main"
}
