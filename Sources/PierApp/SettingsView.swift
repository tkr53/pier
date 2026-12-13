import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    private static let helperRelativePath = "Contents/Helpers/pier"

    @Environment(ApprovalNotifier.self) private var notifier

    @AppStorage(SettingsKey.startsContainerSystemAtLaunch) private var startsContainerSystemAtLaunch = true
    @State private var isLaunchAtLoginEnabled = SMAppService.mainApp.status != .notRegistered
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: $isLaunchAtLoginEnabled)
                    .disabled(!isRunningFromBundle)
                    .onChange(of: isLaunchAtLoginEnabled) { _, isEnabled in updateLoginItem(isEnabled) }
                if !isRunningFromBundle {
                    Text("Available only when Pier runs as an .app").font(.caption).foregroundStyle(.secondary)
                }
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Start apple/container when Pier launches", isOn: $startsContainerSystemAtLaunch)
            }
            Section("Approvals") {
                LabeledContent("Notifications") {
                    Text(notificationStatus).foregroundStyle(notifier.permission == .denied ? .red : .secondary)
                }
                if notifier.permission == .denied {
                    Text("Pier can't alert you about pending approvals while it is in the background. Turn on notifications for Pier.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Notification Settings", action: openNotificationSettings)
                }
            }
            Section("AI agents") {
                LabeledContent("MCP registration command") {
                    Text(mcpCommand).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .task { await notifier.refreshPermission() }
    }

    // swift run で起動した実行ファイルには Bundle 識別子がなく、ログイン項目として登録できない
    private var isRunningFromBundle: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private var mcpCommand: String {
        let helper = isRunningFromBundle
            ? Bundle.main.bundleURL.appendingPathComponent(Self.helperRelativePath).path
            : "<Pier.app>/\(Self.helperRelativePath)"
        return "claude mcp add pier -- '\(helper)' mcp"
    }

    private var notificationStatus: String {
        switch notifier.permission {
        case .allowed: String(localized: "On")
        case .denied: String(localized: "Off")
        case .notDetermined: String(localized: "Not set")
        case .unavailable: String(localized: "Available only when Pier runs as an .app")
        }
    }

    private func openNotificationSettings() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier,
              let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleIdentifier)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func updateLoginItem(_ isEnabled: Bool) {
        let isAlreadyInState = isEnabled == (SMAppService.mainApp.status != .notRegistered)
        // 失敗時にトグルを戻すと onChange が再び呼ばれるため、状態が一致していれば何もしない
        guard !isAlreadyInState else { return }
        do {
            if isEnabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = SMAppService.mainApp.status == .requiresApproval
                ? String(localized: "Allow Pier in System Settings › General › Login Items")
                : nil
        } catch {
            loginItemError = String(localized: "Could not change the login item: \(error.localizedDescription)")
            isLaunchAtLoginEnabled = SMAppService.mainApp.status != .notRegistered
        }
    }
}
