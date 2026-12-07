import Foundation
import UserNotifications
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Sends local macOS notifications for quota threshold warnings and post-reset
/// recovery. Safely no-ops when invoked outside an `.app` bundle (e.g. offscreen
/// preview rendering).
@MainActor
final class QuotaNotifier: ObservableObject {
    @Published private(set) var authorizationHint: String?

    private static var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
            && Bundle.main.bundleIdentifier != nil
    }

    func requestAuthorizationIfNeeded() {
        guard Self.isAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    Task { @MainActor in
                        self.authorizationHint = granted
                            ? nil
                            : L10n.t(
                                "通知权限未开启，请在「系统设置 → 通知 → PlanMeter」中允许。",
                                "Notifications are off. Enable them in System Settings → Notifications → PlanMeter.")
                    }
                }
            case .denied:
                Task { @MainActor in
                    self.authorizationHint = L10n.t(
                        "通知权限已关闭，请在「系统设置 → 通知 → PlanMeter」中开启。",
                        "Notifications are disabled in System Settings → Notifications → PlanMeter.")
                }
            default:
                Task { @MainActor in
                    self.authorizationHint = nil
                }
            }
        }
    }

    func post(_ events: [QuotaAlertEvent]) {
        guard Self.isAppBundle, !events.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: event.id,
                content: content,
                trigger: nil)
            center.add(request)
        }
    }
}
