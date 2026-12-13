import AppKit
import PierCore
import PierDashboard
import UserNotifications

/// Pier を前面に出していなくても承認待ちに気づけるよう、システム通知で知らせ、通知からそのまま答えられるようにする。
@MainActor
final class ApprovalNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let categoryIdentifier = "approval"
    private static let allowActionIdentifier = "allow"
    private static let denyActionIdentifier = "deny"

    private let model: DashboardModel
    private let center: UNUserNotificationCenter?
    private var tracker = ApprovalNotificationTracker()
    /// 通知を押したときにメインウィンドウを開く。SwiftUI の openWindow は画面からしか取れないため、画面側が差し込む。
    var openMainWindow: (() -> Void)?

    init(model: DashboardModel) {
        self.model = model
        // .app に入っていない実行ファイル（.build/debug/PierApp など）で通知センターに触ると例外で落ちるため、通知を出さない
        center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
        super.init()
        guard let center else { return }
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.categoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: Self.allowActionIdentifier, title: String(localized: "Allow")),
                    UNNotificationAction(identifier: Self.denyActionIdentifier, title: String(localized: "Deny")),
                ],
                intentIdentifiers: []
            )
        ])
        Task {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                FileHandle.standardError.write(Data("pier: could not request notification permission: \(error)\n".utf8))
            }
        }
    }

    func update() {
        guard let center else { return }
        let changes = tracker.update(pending: model.pendingApprovals, isAppActive: NSApplication.shared.isActive)
        let withdrawnIDs = changes.toWithdraw.map(\.uuidString)
        if !withdrawnIDs.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: withdrawnIDs)
        }
        for request in changes.toNotify {
            center.add(makeNotification(for: request)) { error in
                guard let error else { return }
                FileHandle.standardError.write(Data("pier: could not post the approval notification: \(error)\n".utf8))
            }
        }
    }

    private func makeNotification(for request: ApprovalRequest) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = request.displayTitle
        content.subtitle = request.requesterLine
        content.body = request.detail
        content.categoryIdentifier = Self.categoryIdentifier
        content.sound = .default
        return UNNotificationRequest(identifier: request.id.uuidString, content: content, trigger: nil)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let actionIdentifier = response.actionIdentifier
        let requestID = UUID(uuidString: response.notification.request.identifier)
        await handle(actionIdentifier: actionIdentifier, requestID: requestID)
    }

    /// Pier を見ているならカードが出ているので、重ねて通知を見せない。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }

    private func handle(actionIdentifier: String, requestID: UUID?) async {
        switch actionIdentifier {
        case Self.allowActionIdentifier, Self.denyActionIdentifier:
            // 通知が残っている間に答え済みや時間切れになっていれば、MCP 側はもう待っていないので何もしない
            guard let request = model.pendingApprovals.first(where: { $0.id == requestID }) else { return }
            await model.respond(to: request, isApproved: actionIdentifier == Self.allowActionIdentifier)
        default:
            NSApplication.shared.activate()
            openMainWindow?()
        }
    }
}
