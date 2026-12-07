import Foundation
import ServiceManagement
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Manages macOS native Launch at Login via `SMAppService.mainApp` (macOS 13+).
@MainActor
final class LaunchAtLoginController: ObservableObject {
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var statusHint: String?

    init() {
        self.sync()
    }

    func sync() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            self.isEnabled = true
            self.statusHint = nil
        case .requiresApproval:
            self.isEnabled = true
            self.statusHint = L10n.t(
                "请在「系统设置 → 通用 → 登录项」中允许 PlanMeter。",
                "Allow PlanMeter in System Settings → General → Login Items.")
        case .notRegistered:
            self.isEnabled = false
            self.statusHint = nil
        case .notFound:
            self.isEnabled = false
            self.statusHint = L10n.t(
                "请先安装到「应用程序」文件夹后再开启开机自启。",
                "Install PlanMeter into /Applications before enabling Launch at Login.")
        @unknown default:
            self.isEnabled = false
            self.statusHint = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            self.sync()
        } catch {
            self.sync()
            self.statusHint = L10n.t(
                "无法更改登录项状态：\(error.localizedDescription)",
                "Could not update Login Item: \(error.localizedDescription)")
        }
    }
}
