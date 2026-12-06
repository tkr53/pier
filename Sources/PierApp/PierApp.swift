import AppKit
import PierCore
import PierDashboard
import RuntimeKit
import RuntimeXPC
import SwiftUI

@main
struct PierApp: App {
    private static let pollingInterval = Duration.seconds(2)

    @State private var model: DashboardModel

    init() {
        // Info.plist を持たない SwiftPM 実行ファイルは既定で背景アプリ扱いになり、Dock もメニューも出ないため
        NSApplication.shared.setActivationPolicy(.regular)
        let runtime = ActivityRecordingRuntime(base: XPCContainerRuntime(), log: FileActivityLog(), actor: .gui)
        let resources = ActivityRecordingResourceRuntime(base: XPCResourceRuntime(), log: FileActivityLog(), actor: .gui)
        let model = DashboardModel(runtime: runtime, activityLog: FileActivityLog(), approvals: FileApprovalChannel(), resources: resources)
        _model = State(initialValue: model)
        // ウィンドウを閉じてもメニューバーの表示を最新に保つため、ポーリングは画面ではなくアプリに持たせる
        Task { @MainActor in
            while !Task.isCancelled {
                await model.refresh()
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
            SettingsView()
        }
    }
}

enum WindowID {
    static let main = "main"
}
