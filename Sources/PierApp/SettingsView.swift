import ServiceManagement
import SwiftUI

struct SettingsView: View {
    private static let helperRelativePath = "Contents/Helpers/pier"

    @State private var isLaunchAtLoginEnabled = SMAppService.mainApp.status != .notRegistered
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("起動") {
                Toggle("ログイン時に起動", isOn: $isLaunchAtLoginEnabled)
                    .disabled(!isRunningFromBundle)
                    .onChange(of: isLaunchAtLoginEnabled) { _, isEnabled in updateLoginItem(isEnabled) }
                if !isRunningFromBundle {
                    Text(".app として起動したときだけ設定できます").font(.caption).foregroundStyle(.secondary)
                }
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("AI エージェント") {
                LabeledContent("MCP の登録コマンド") {
                    Text(mcpCommand).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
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
                ? "システム設定 › 一般 › ログイン項目 で Pier を許可してください"
                : nil
        } catch {
            loginItemError = "ログイン項目を変更できませんでした: \(error.localizedDescription)"
            isLaunchAtLoginEnabled = SMAppService.mainApp.status != .notRegistered
        }
    }
}
