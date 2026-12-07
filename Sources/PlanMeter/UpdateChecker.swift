import Foundation
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

public struct ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let tagName: String
    public let releaseURL: URL
}

/// Checks GitHub Releases (`Answer-version/plan-meter`) for newer versions.
/// Auto-checks quietly at most once per 24 hours, and supports manual checks
/// from Settings -> About.
@MainActor
final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable(ReleaseInfo)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var dismissedTag: String?

    private static let latestReleaseURL =
        URL(string: "https://api.github.com/repos/Answer-version/plan-meter/releases/latest")!
    private static let lastCheckKey = "planmeter.lastUpdateCheckAt"
    private static let dismissedKey = "planmeter.dismissedUpdateTag"

    private var autoCheckTask: Task<Void, Never>?

    init() {
        self.dismissedTag = UserDefaults.standard.string(forKey: Self.dismissedKey)
    }

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.4.0"
    }

    var currentVersion: AppVersion {
        AppVersion(self.currentVersionString) ?? AppVersion(major: 0, minor: 4, patch: 0)
    }

    /// Non-nil when a newer release exists and has not been dismissed by the user.
    var bannerRelease: ReleaseInfo? {
        guard case let .updateAvailable(info) = self.state else { return nil }
        return self.dismissedTag == info.tagName ? nil : info
    }

    /// Quietly checks for updates 15 seconds after launch if >24h since last check.
    func scheduleAutoCheck() {
        self.autoCheckTask?.cancel()
        self.autoCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self else { return }
            let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
            if let last, Date().timeIntervalSince(last) < 24 * 3600 {
                return
            }
            await self.check(manual: false)
        }
    }

    func checkNow() {
        Task { @MainActor in
            await self.check(manual: true)
        }
    }

    func dismissBanner(for tag: String) {
        self.dismissedTag = tag
        UserDefaults.standard.set(tag, forKey: Self.dismissedKey)
    }

    private func check(manual: Bool) async {
        if case .checking = self.state { return }
        if manual {
            self.state = .checking
        }

        do {
            let json = try await HTTP.json(
                Self.latestReleaseURL,
                headers: [
                    "Accept": "application/vnd.github+json",
                    "User-Agent": "PlanMeter/\(self.currentVersionString) (macOS)",
                ],
                timeout: 10)

            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)

            guard let tag = json["tag_name"] as? String,
                  let remoteVersion = AppVersion(tag),
                  let htmlURLString = json["html_url"] as? String,
                  let releaseURL = URL(string: htmlURLString)
            else {
                if manual {
                    self.state = .failed(L10n.t("无法解析发布信息", "Unable to parse release info"))
                }
                return
            }

            if remoteVersion > self.currentVersion {
                let info = ReleaseInfo(version: remoteVersion, tagName: tag, releaseURL: releaseURL)
                if manual && self.dismissedTag == tag {
                    self.dismissedTag = nil
                    UserDefaults.standard.removeObject(forKey: Self.dismissedKey)
                }
                self.state = .updateAvailable(info)
            } else if manual {
                self.state = .upToDate
            } else {
                self.state = .idle
            }
        } catch {
            if manual {
                self.state = .failed(error.localizedDescription)
            }
        }
    }
}
