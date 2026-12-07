import AppKit
import SwiftUI
@preconcurrency import WebKit
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Manages PlanMeter's own persistent WebKit cookie session for `gemini.google.com`
/// (plus optional manual cookie header override). Never touches Chrome or other
/// browsers' Keychain / cookie stores.
@MainActor
enum GeminiWebSession {
    static let usageURL = URL(string: "https://gemini.google.com/usage")!
    static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let authCookieNames: Set<String> = [
        "__Secure-1PSID",
        "__Secure-3PSID",
        "SID",
        "SAPISID",
    ]

    static func cookieHeader() async -> String? {
        if let manual = GeminiWebCredentials.loadFallbackCookie(), !manual.isEmpty {
            return manual
        }
        return await self.webKitCookieHeader()
    }

    static func webKitCookieHeader() async -> String? {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { items in
                continuation.resume(returning: items)
            }
        }
        return self.buildHeader(from: cookies, now: Date())
    }

    static func hasManualCookie() -> Bool {
        GeminiWebCredentials.loadFallbackCookie() != nil
    }

    static func hasActiveSession() async -> Bool {
        await self.cookieHeader() != nil
    }

    /// Quietly loads `gemini.google.com/usage` in a short-lived offscreen WKWebView
    /// so Google's own page script can rotate short-lived `__Secure-1PSIDTS` /
    /// `__Secure-3PSIDTS` cookies using the long-lived `__Secure-1PSID` session.
    /// Tears down the WKWebView immediately once done or after timeout.
    static func silentRefreshCookies() async -> String? {
        // Manual cookies cannot be rotated by WebKit.
        if self.hasManualCookie() { return nil }
        guard await self.webKitCookieHeader() != nil else { return nil }

        let refresher = SilentCookieRefresher()
        return await refresher.refresh(timeoutSeconds: 10)
    }

    static func clearSession() async {
        GeminiWebCredentials.clearManualCookie()
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { items in
                continuation.resume(returning: items)
            }
        }
        for cookie in cookies where self.isGeminiOrGoogleDomain(cookie.domain) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.delete(cookie) {
                    continuation.resume()
                }
            }
        }
    }

    private static func isGeminiOrGoogleDomain(_ domain: String) -> Bool {
        let lower = domain.lowercased()
        let stripped = lower.hasPrefix(".") ? String(lower.dropFirst()) : lower
        return stripped == "gemini.google.com" || stripped == "google.com"
    }

    private static func buildHeader(from cookies: [HTTPCookie], now: Date) -> String? {
        let relevant = cookies.filter { cookie in
            guard self.isGeminiOrGoogleDomain(cookie.domain) else { return false }
            if let expires = cookie.expiresDate, expires <= now { return false }
            return !cookie.name.isEmpty
        }

        // Prefer exact gemini.google.com cookies over broad .google.com cookies.
        var byName: [String: HTTPCookie] = [:]
        for cookie in relevant {
            if let existing = byName[cookie.name] {
                let existingSpecific = existing.domain.lowercased().contains("gemini.google.com")
                let candidateSpecific = cookie.domain.lowercased().contains("gemini.google.com")
                if candidateSpecific && !existingSpecific {
                    byName[cookie.name] = cookie
                } else if candidateSpecific == existingSpecific, cookie.path.count > existing.path.count {
                    byName[cookie.name] = cookie
                }
            } else {
                byName[cookie.name] = cookie
            }
        }

        let hasAuth = byName.keys.contains { self.authCookieNames.contains($0) }
        guard hasAuth else { return nil }

        return byName.values
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }
}

/// Native macOS window hosting a WKWebView for signing into `gemini.google.com/usage`.
@MainActor
final class GeminiLoginWindowController: NSObject, NSWindowDelegate {
    static let shared = GeminiLoginWindowController()

    private var window: NSWindow?
    private var onComplete: (() -> Void)?

    func show(onComplete: @escaping () -> Void) {
        self.onComplete = onComplete

        if let existing = self.window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = GeminiLoginSheetView(
            onFinish: { [weak self] in
                guard let self else { return }
                let callback = self.onComplete
                self.window?.close()
                callback?()
            })

        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = L10n.t("登录 Gemini App — PlanMeter", "Sign in to Gemini App — PlanMeter")
        win.setContentSize(NSSize(width: 540, height: 720))
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = win
    }

    func windowWillClose(_ notification: Notification) {
        self.window = nil
    }
}

private struct GeminiLoginSheetView: View {
    let onFinish: () -> Void

    @State private var currentURL: URL? = GeminiWebSession.usageURL
    @State private var detectedSession = false
    @State private var reloadTrigger = UUID()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: self.detectedSession ? "checkmark.circle.fill" : "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(self.detectedSession ? Color(hex: 0x10A37F) : Color(hex: 0x4285F4))

                VStack(alignment: .leading, spacing: 1) {
                    Text(self.detectedSession
                        ? L10n.t("已检测到 Gemini 登录态", "Gemini session detected")
                        : L10n.t("登录 Google 账号以读取 Gemini App 额度", "Sign in to Google to read Gemini App quotas"))
                        .font(.system(size: 12, weight: .semibold))
                    Text(self.detectedSession
                        ? L10n.t("确认页面已显示正确的 Google 账号后，点击右侧按钮立即同步。", "Verify your Google account, then click Done to fetch quotas.")
                        : L10n.t("登录完成后若未自动跳转，请点击「前往额度页」或直接点击右侧按钮。", "After signing in, open Usage Page or click Done to sync."))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button(L10n.t("前往额度页", "Usage Page")) {
                    self.reloadTrigger = UUID()
                }
                .controlSize(.small)

                Button(L10n.t("完成并读取", "Done & Sync")) {
                    self.onFinish()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial)

            Divider()

            GeminiWebViewRepresentable(
                url: GeminiWebSession.usageURL,
                reloadTrigger: self.reloadTrigger,
                onNavigate: { url in
                    self.currentURL = url
                    Task { @MainActor in
                        self.detectedSession = await GeminiWebSession.webKitCookieHeader() != nil
                    }
                })
        }
        .frame(minWidth: 460, minHeight: 580)
    }
}

private struct GeminiWebViewRepresentable: NSViewRepresentable {
    let url: URL
    let reloadTrigger: UUID
    let onNavigate: (URL?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onNavigate: self.onNavigate)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = GeminiWebSession.safariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastTrigger = self.reloadTrigger
        webView.load(URLRequest(url: self.url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastTrigger != self.reloadTrigger {
            context.coordinator.lastTrigger = self.reloadTrigger
            webView.load(URLRequest(url: self.url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onNavigate: (URL?) -> Void
        var lastTrigger: UUID?

        init(onNavigate: @escaping (URL?) -> Void) {
            self.onNavigate = onNavigate
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            self.onNavigate(webView.url)
        }

        // Handle target="_blank" links inside the same login window.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures) -> WKWebView?
        {
            if navigationAction.targetFrame == nil, let requestURL = navigationAction.request.url {
                webView.load(URLRequest(url: requestURL))
            }
            return nil
        }
    }
}

/// Short-lived headless WKWebView runner that triggers Google's RotateCookies
/// flow without showing any window or keeping WebKit resident in memory.
@MainActor
private final class SilentCookieRefresher: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?

    func refresh(timeoutSeconds: Double) async -> String? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            view.customUserAgent = GeminiWebSession.safariUserAgent
            view.navigationDelegate = self
            self.webView = view
            view.load(URLRequest(url: GeminiWebSession.usageURL))

            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.finishWithCurrentCookies()
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void)
    {
        if let url = navigationAction.request.url {
            let host = url.host?.lowercased() ?? ""
            let path = url.path.lowercased()
            // Interactive Google sign-in or /sorry verification requires the user.
            if (host == "accounts.google.com" && (path.contains("signin") || path.contains("servicelogin") || path.contains("challenge")))
                || (host.hasSuffix("google.com") && path.hasPrefix("/sorry"))
            {
                decisionHandler(.cancel)
                self.complete(with: nil)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let host = webView.url?.host?.lowercased(), host == "gemini.google.com" else {
            return
        }
        // Give Google's page ~1.5s to complete background RotateCookies XHR, then harvest.
        self.settleTask?.cancel()
        self.settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await self?.finishWithCurrentCookies()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.complete(with: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.complete(with: nil)
    }

    private func finishWithCurrentCookies() async {
        guard self.continuation != nil else { return }
        let refreshed = await GeminiWebSession.webKitCookieHeader()
        self.complete(with: refreshed)
    }

    private func complete(with result: String?) {
        self.timeoutTask?.cancel()
        self.timeoutTask = nil
        self.settleTask?.cancel()
        self.settleTask = nil
        self.webView?.stopLoading()
        self.webView?.navigationDelegate = nil
        self.webView = nil
        if let continuation = self.continuation {
            self.continuation = nil
            continuation.resume(returning: result)
        }
    }
}
