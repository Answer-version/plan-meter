import AppKit
import Combine
import Foundation
import Network
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshots: [ProviderSnapshot] = []
    @Published private(set) var refreshingProviders: Set<ProviderID> = []
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var cooldownUntil: [ProviderID: Date] = [:]

    @Published var enabledProviders: Set<ProviderID> {
        didSet {
            self.saveSettings()
            let newlyEnabled = self.enabledProviders.subtracting(oldValue)
            // Drop snapshots for providers turned off immediately so UI updates cleanly.
            self.snapshots = self.snapshots.filter { self.enabledProviders.contains($0.id) }
            for id in newlyEnabled {
                self.refresh(provider: id, force: true)
            }
            self.rescheduleTimers()
        }
    }

    @Published var refreshMinutes: Int {
        didSet {
            self.saveSettings()
            self.nextRefreshAt = Date().addingTimeInterval(Double(self.refreshMinutes) * 60)
            self.rescheduleTimers()
        }
    }

    @Published var menuBarDisplayMode: MenuBarDisplayMode {
        didSet { self.saveSettings() }
    }

    @Published var menuBarPinnedProvider: ProviderID {
        didSet { self.saveSettings() }
    }

    /// Subset of providers considered when `menuBarDisplayMode == .lowest`.
    @Published var menuBarLowestProviders: Set<ProviderID> {
        didSet { self.saveSettings() }
    }

    /// Which Antigravity quota pool(s) participate in menu bar calculations.
    @Published var antigravityQuotaScope: AntigravityQuotaScope {
        didSet { self.saveSettings() }
    }

    @Published var menuBarMetric: MenuBarMetric {
        didSet { self.saveSettings() }
    }

    @Published var menuBarShowProviderTag: Bool {
        didSet { self.saveSettings() }
    }

    @Published var syncCardMetric: Bool {
        didSet { self.saveSettings() }
    }

    @Published var compactMode: Bool {
        didSet { self.saveSettings() }
    }

    @Published var globalHotKeyEnabled: Bool {
        didSet { self.saveSettings() }
    }

    @Published var alertsEnabled: Bool {
        didSet {
            self.saveSettings()
            if self.alertsEnabled {
                self.notifier.requestAuthorizationIfNeeded()
            }
        }
    }

    @Published var alertThresholdPercent: Int {
        didSet { self.saveSettings() }
    }

    @Published var appLanguage: AppLanguage {
        didSet {
            L10n.language = self.appLanguage
            self.saveSettings()
        }
    }

    @Published var geminiSource: GeminiSource {
        didSet {
            self.saveSettings()
            if oldValue != self.geminiSource {
                self.lastGood.removeValue(forKey: .gemini)
                self.snapshots.removeAll { $0.id == .gemini }
                self.persistCache()
                self.refresh(provider: .gemini, force: true)
            }
        }
    }

    /// User-configurable order of provider cards in the panel.
    @Published var providerOrder: [ProviderID] {
        didSet {
            let normalized = ProviderOrder.normalized(self.providerOrder)
            if normalized != self.providerOrder {
                self.providerOrder = normalized
            }
            self.saveSettings()
            self.sortSnapshots()
        }
    }

    var isRefreshing: Bool {
        !self.refreshingProviders.isEmpty
    }

    func isRefreshing(_ id: ProviderID) -> Bool {
        self.refreshingProviders.contains(id)
    }

    let allProviders: [any UsageProvider] = [
        ClaudeProvider(),
        CodexProvider(),
        GeminiProvider(
            sourceProvider: {
                if let raw = UserDefaults.standard.string(forKey: UsageStore.geminiSourceKey),
                   let source = GeminiSource(rawValue: raw)
                {
                    return source
                }
                return .auto
            },
            webCookieProvider: {
                await GeminiWebSession.cookieHeader()
            },
            webSessionRefresher: {
                await GeminiWebSession.silentRefreshCookies()
            }),
        AntigravityProvider(),
    ]

    let notifier = QuotaNotifier()
    let updateChecker = UpdateChecker()

    private var lastGood: [ProviderID: ProviderSnapshot] = [:]
    private var notifiedAlertKeys: Set<String> = []
    private var providerTasks: [ProviderID: Task<Void, Never>] = [:]
    private var schedulerTask: Task<Void, Never>?
    private var nextRefreshAt: Date?
    private var wakeObserver: NSObjectProtocol?
    private var pathMonitor: NWPathMonitor?
    private var wasNetworkUnavailable = false

    private static let enabledKey = "planmeter.enabledProviders"
    private static let refreshKey = "planmeter.refreshMinutes"
    private static let legacyPercentKey = "planmeter.showMenuBarPercent"
    private static let menuBarModeKey = "planmeter.menuBarDisplayMode"
    private static let menuBarPinnedKey = "planmeter.menuBarPinnedProvider"
    private static let menuBarLowestKey = "planmeter.menuBarLowestProviders"
    private static let antigravityScopeKey = "planmeter.antigravityQuotaScope"
    private static let menuBarMetricKey = "planmeter.menuBarMetric"
    private static let menuBarTagKey = "planmeter.menuBarShowProviderTag"
    private static let syncCardMetricKey = "planmeter.syncCardMetric"
    private static let compactModeKey = "planmeter.compactMode"
    private static let globalHotKeyKey = "planmeter.globalHotKeyEnabled"
    private static let alertsEnabledKey = "planmeter.alertsEnabled"
    private static let alertThresholdKey = "planmeter.alertThresholdPercent"
    private static let languageKey = "planmeter.language"
    nonisolated private static let geminiSourceKey = "planmeter.geminiSource"
    private static let orderKey = "planmeter.providerOrder"
    private static let cacheKey = "planmeter.cachedSnapshots"

    init() {
        let defaults = UserDefaults.standard

        // Distinguish "key never written" (default all enabled) from an explicit
        // empty array (user intentionally disabled every provider).
        if defaults.object(forKey: Self.enabledKey) != nil,
           let raw = defaults.array(forKey: Self.enabledKey) as? [String]
        {
            self.enabledProviders = Set(raw.compactMap(ProviderID.init(rawValue:)))
        } else {
            self.enabledProviders = Set(ProviderID.allCases)
        }

        let savedMinutes = defaults.integer(forKey: Self.refreshKey)
        self.refreshMinutes = savedMinutes > 0 ? savedMinutes : 5

        if let rawMode = defaults.string(forKey: Self.menuBarModeKey),
           let mode = MenuBarDisplayMode(rawValue: rawMode)
        {
            self.menuBarDisplayMode = mode
        } else if let legacyShow = defaults.object(forKey: Self.legacyPercentKey) as? Bool {
            self.menuBarDisplayMode = legacyShow ? .lowest : .iconOnly
        } else {
            self.menuBarDisplayMode = .lowest
        }

        if let rawPinned = defaults.string(forKey: Self.menuBarPinnedKey),
           let pinned = ProviderID(rawValue: rawPinned)
        {
            self.menuBarPinnedProvider = pinned
        } else {
            self.menuBarPinnedProvider = .claude
        }

        if defaults.object(forKey: Self.menuBarLowestKey) != nil,
           let rawLowest = defaults.array(forKey: Self.menuBarLowestKey) as? [String]
        {
            self.menuBarLowestProviders = Set(rawLowest.compactMap(ProviderID.init(rawValue:)))
        } else {
            self.menuBarLowestProviders = Set(ProviderID.allCases)
        }

        if let rawScope = defaults.string(forKey: Self.antigravityScopeKey),
           let scope = AntigravityQuotaScope(rawValue: rawScope)
        {
            self.antigravityQuotaScope = scope
        } else {
            self.antigravityQuotaScope = .all
        }

        if let rawMetric = defaults.string(forKey: Self.menuBarMetricKey),
           let metric = MenuBarMetric(rawValue: rawMetric)
        {
            self.menuBarMetric = metric
        } else {
            self.menuBarMetric = .remaining
        }

        self.menuBarShowProviderTag = defaults.object(forKey: Self.menuBarTagKey) as? Bool ?? true
        self.syncCardMetric = defaults.object(forKey: Self.syncCardMetricKey) as? Bool ?? false
        self.compactMode = defaults.object(forKey: Self.compactModeKey) as? Bool ?? false
        self.globalHotKeyEnabled = defaults.object(forKey: Self.globalHotKeyKey) as? Bool ?? true
        self.alertsEnabled = defaults.object(forKey: Self.alertsEnabledKey) as? Bool ?? false
        let savedThreshold = defaults.integer(forKey: Self.alertThresholdKey)
        self.alertThresholdPercent = savedThreshold >= 50 ? savedThreshold : 85

        let loadedLanguage: AppLanguage
        if let rawLang = defaults.string(forKey: Self.languageKey),
           let lang = AppLanguage(rawValue: rawLang)
        {
            loadedLanguage = lang
        } else {
            loadedLanguage = .system
        }
        self.appLanguage = loadedLanguage
        L10n.language = loadedLanguage

        if let rawGeminiSource = defaults.string(forKey: Self.geminiSourceKey),
           let source = GeminiSource(rawValue: rawGeminiSource)
        {
            self.geminiSource = source
        } else {
            self.geminiSource = .auto
        }

        if let raw = defaults.array(forKey: Self.orderKey) as? [String] {
            self.providerOrder = ProviderOrder.normalized(raw.compactMap(ProviderID.init(rawValue:)))
        } else {
            self.providerOrder = ProviderID.allCases
        }

        self.restoreCache()
    }

    func start() {
        self.setupSystemObservers()
        self.refresh(force: true)
        self.updateChecker.scheduleAutoCheck()
    }

    func stop() {
        self.schedulerTask?.cancel()
        self.schedulerTask = nil
        for task in self.providerTasks.values {
            task.cancel()
        }
        self.providerTasks.removeAll()
        self.refreshingProviders.removeAll()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        self.pathMonitor?.cancel()
        self.pathMonitor = nil
    }

    /// Refresh all enabled providers. Automatic calls respect 429 cooldowns;
    /// explicit user actions pass `force: true`.
    func refresh(force: Bool = true) {
        let now = Date()
        for id in self.providerOrder where self.enabledProviders.contains(id) {
            self.refresh(provider: id, force: force, now: now)
        }
        self.nextRefreshAt = now.addingTimeInterval(Double(self.refreshMinutes) * 60)
        self.rescheduleTimers()
    }

    /// Refresh a single provider without disturbing others (avoids triggering
    /// rate limits on healthy providers when retrying one card).
    func refresh(provider id: ProviderID, force: Bool = true, now: Date = Date()) {
        guard self.enabledProviders.contains(id) else { return }
        guard self.providerTasks[id] == nil else { return }
        guard let provider = self.allProviders.first(where: { $0.id == id }) else { return }

        if !force, let until = self.cooldownUntil[id], until > now {
            return
        }

        self.refreshingProviders.insert(id)
        self.providerTasks[id] = Task { [weak self] in
            let fetchTime = Date()
            let result = await Task.detached(priority: .utility) {
                await provider.fetch(now: fetchTime)
            }.value

            guard let self else { return }
            self.refreshingProviders.remove(id)
            self.providerTasks[id] = nil
            guard !Task.isCancelled else { return }

            if self.enabledProviders.contains(id) {
                self.apply(result)
                self.lastRefresh = Date()
                self.persistCache()
                self.rescheduleTimers()
            }
        }
    }

    func refreshIfStale(maxAge: TimeInterval = 45) {
        let now = Date()
        if let last = self.lastRefresh, now.timeIntervalSince(last) < maxAge {
            // Even within maxAge, refresh any provider whose window just reset.
            for id in self.providersWithExpiredWindows(now: now) {
                self.refresh(provider: id, force: false, now: now)
            }
            return
        }
        self.refresh(force: false)
    }

    // MARK: - Scheduling & System Observers

    private func setupSystemObservers() {
        if self.wakeObserver == nil {
            self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main)
            { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIfStale(maxAge: 15)
                }
            }
        }

        if self.pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let satisfied = path.status == .satisfied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !satisfied {
                        self.wasNetworkUnavailable = true
                    } else if self.wasNetworkUnavailable {
                        self.wasNetworkUnavailable = false
                        self.refreshIfStale(maxAge: 10)
                    }
                }
            }
            monitor.start(queue: DispatchQueue.global(qos: .utility))
            self.pathMonitor = monitor
        }
    }

    /// Sleeps once until the next scheduled event (either the regular refresh
    /// interval or 3 seconds after the earliest quota window reset). Zero 1s
    /// polling overhead when the popover is closed.
    private func rescheduleTimers() {
        self.schedulerTask?.cancel()
        self.schedulerTask = nil

        guard !self.enabledProviders.isEmpty else { return }

        let now = Date()
        if self.nextRefreshAt == nil {
            self.nextRefreshAt = now.addingTimeInterval(Double(self.refreshMinutes) * 60)
        }

        let regularTarget = self.nextRefreshAt ?? now.addingTimeInterval(Double(self.refreshMinutes) * 60)
        let resetTarget = self.earliestUpcomingReset(after: now)?.addingTimeInterval(3)

        let wakeAt: Date
        let isResetWake: Bool
        if let resetTarget, resetTarget < regularTarget {
            wakeAt = resetTarget
            isResetWake = true
        } else {
            wakeAt = regularTarget
            isResetWake = false
        }

        let delay = max(wakeAt.timeIntervalSince(now), 2)
        self.schedulerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            let firedAt = Date()
            if isResetWake {
                let due = self.providersWithExpiredWindows(now: firedAt)
                for id in due {
                    self.refresh(provider: id, force: false, now: firedAt)
                }
                if firedAt >= regularTarget {
                    self.nextRefreshAt = firedAt.addingTimeInterval(Double(self.refreshMinutes) * 60)
                    self.refresh(force: false)
                } else {
                    self.rescheduleTimers()
                }
            } else {
                self.nextRefreshAt = firedAt.addingTimeInterval(Double(self.refreshMinutes) * 60)
                self.refresh(force: false)
            }
        }
    }

    private func earliestUpcomingReset(after now: Date) -> Date? {
        self.snapshots
            .filter { self.enabledProviders.contains($0.id) && $0.state == .ok }
            .flatMap(\.windows)
            .compactMap(\.resetsAt)
            .filter { $0 > now }
            .min()
    }

    private func providersWithExpiredWindows(now: Date) -> [ProviderID] {
        var result: [ProviderID] = []
        for snapshot in self.snapshots where self.enabledProviders.contains(snapshot.id) && snapshot.state == .ok {
            let hasExpiredWindow = snapshot.windows.contains { window in
                guard let reset = window.resetsAt else { return false }
                // Only treat windows whose reset passed after the snapshot was fetched.
                return reset <= now && reset > snapshot.updatedAt
            }
            if hasExpiredWindow {
                result.append(snapshot.id)
            }
        }
        return result
    }

    // MARK: - Snapshot Merge

    private func apply(_ fresh: ProviderSnapshot) {
        var result = fresh
        if let retryAfter = fresh.retryAfter {
            self.cooldownUntil[fresh.id] = retryAfter
        } else if fresh.state == .ok {
            self.cooldownUntil.removeValue(forKey: fresh.id)
        }

        let previousGood = self.lastGood[fresh.id]

        switch fresh.state {
        case .ok:
            result.warning = nil
            if self.alertsEnabled {
                let events = QuotaAlertEvaluator.evaluate(
                    previous: previousGood,
                    current: result,
                    thresholdPercent: self.alertThresholdPercent,
                    alreadyNotifiedKeys: &self.notifiedAlertKeys)
                self.notifier.post(events)
            }
            self.lastGood[fresh.id] = result
        case .needsLogin, .unsupported:
            // Auth is explicitly missing/expired or unsupported: do not mask it
            // with stale cached bars.
            self.lastGood.removeValue(forKey: fresh.id)
        case .error:
            if let cached = self.lastGood[fresh.id], !cached.windows.isEmpty {
                var merged = cached
                merged.warning = L10n.t(
                    "本次刷新失败，显示上次成功的数据：\(fresh.message ?? "未知错误")",
                    "Refresh failed — showing last cached data: \(fresh.message ?? "Unknown error")")
                merged.errorDetail = fresh.errorDetail
                merged.retryAfter = fresh.retryAfter
                result = merged
            }
        }

        if let index = self.snapshots.firstIndex(where: { $0.id == result.id }) {
            self.snapshots[index] = result
        } else {
            self.snapshots.append(result)
        }
        self.sortSnapshots()
    }

    private func sortSnapshots() {
        let order = Dictionary(uniqueKeysWithValues: self.providerOrder.enumerated().map { ($1, $0) })
        self.snapshots.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    // MARK: - Menu Bar Readout & Tooltip

    func menuBarReadout(now: Date = Date()) -> MenuBarReadout {
        MenuBarFormatter.readout(
            snapshots: self.snapshots,
            enabledProviders: self.enabledProviders,
            providerOrder: self.providerOrder,
            mode: self.menuBarDisplayMode,
            pinnedProvider: self.menuBarPinnedProvider,
            includedProviders: self.menuBarLowestProviders,
            antigravityScope: self.antigravityQuotaScope,
            metric: self.menuBarMetric,
            showProviderTag: self.menuBarShowProviderTag,
            now: now)
    }

    func menuBarTooltip(now: Date = Date()) -> String {
        Self.formatTooltip(
            snapshots: self.snapshots,
            enabledProviders: self.enabledProviders,
            providerOrder: self.providerOrder,
            metric: self.menuBarMetric,
            antigravityScope: self.antigravityQuotaScope,
            now: now)
    }

    static func formatTooltip(
        snapshots: [ProviderSnapshot],
        enabledProviders: Set<ProviderID>,
        providerOrder: [ProviderID],
        metric: MenuBarMetric,
        antigravityScope: AntigravityQuotaScope = .all,
        language: AppLanguage = L10n.language,
        now: Date = Date()) -> String
    {
        let en = language.isEnglish
        var lines = [en ? "PlanMeter — AI Plan Quotas" : "PlanMeter — AI 套餐额度"]
        let ordered = providerOrder.filter { enabledProviders.contains($0) }
        for id in ordered {
            guard let snap = snapshots.first(where: { $0.id == id }) else { continue }
            let rem: Int? = (snap.id == .antigravity && antigravityScope != .all)
                ? snap.lowestRemainingPercent(now: now, windowFilter: antigravityScope.matches)
                : snap.lowestRemainingPercent(now: now)
            if let rem {
                let scopeNote = (snap.id == .antigravity && antigravityScope != .all)
                    ? " · \(antigravityScope.label)"
                    : ""
                let tier = snap.plan.map { " (\($0)\(scopeNote))" } ?? (scopeNote.isEmpty ? "" : " (\(antigravityScope.label))")
                switch metric {
                case .remaining:
                    lines.append(en ? "\(snap.name)\(tier): \(rem)% left" : "\(snap.name)\(tier)：剩余 \(rem)%")
                case .used:
                    let used = max(0, min(100, 100 - rem))
                    lines.append(en ? "\(snap.name)\(tier): \(used)% used" : "\(snap.name)\(tier)：已用 \(used)%")
                }
            } else if snap.state != .ok {
                let statusText = snap.state == .needsLogin
                    ? (en ? "Sign in required" : "需登录")
                    : (en ? "Error" : "读取异常")
                lines.append(en ? "\(snap.name): \(statusText)" : "\(snap.name)：\(statusText)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Settings

    func moveProvider(_ id: ProviderID, by offset: Int) {
        self.providerOrder = ProviderOrder.moving(self.providerOrder, id: id, by: offset)
    }

    func moveProvider(_ source: ProviderID, before target: ProviderID) {
        self.providerOrder = ProviderOrder.moving(self.providerOrder, source: source, before: target)
    }

    func resetProviderOrder() {
        self.providerOrder = ProviderID.allCases
    }

    func openGeminiLogin() {
        GeminiLoginWindowController.shared.show { [weak self] in
            guard let self else { return }
            self.cooldownUntil.removeValue(forKey: .gemini)
            self.refresh(provider: .gemini, force: true)
        }
    }

    func saveGeminiManualCookie(_ raw: String) {
        GeminiWebCredentials.saveManualCookie(raw)
        self.cooldownUntil.removeValue(forKey: .gemini)
        self.refresh(provider: .gemini, force: true)
    }

    func clearGeminiWebSession() {
        Task { @MainActor in
            await GeminiWebSession.clearSession()
            self.lastGood.removeValue(forKey: .gemini)
            self.snapshots.removeAll { $0.id == .gemini }
            self.persistCache()
            self.refresh(provider: .gemini, force: true)
        }
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(self.enabledProviders.map(\.rawValue), forKey: Self.enabledKey)
        defaults.set(self.refreshMinutes, forKey: Self.refreshKey)
        defaults.set(self.menuBarDisplayMode.rawValue, forKey: Self.menuBarModeKey)
        defaults.set(self.menuBarPinnedProvider.rawValue, forKey: Self.menuBarPinnedKey)
        defaults.set(self.menuBarLowestProviders.map(\.rawValue), forKey: Self.menuBarLowestKey)
        defaults.set(self.antigravityQuotaScope.rawValue, forKey: Self.antigravityScopeKey)
        defaults.set(self.menuBarMetric.rawValue, forKey: Self.menuBarMetricKey)
        defaults.set(self.menuBarShowProviderTag, forKey: Self.menuBarTagKey)
        defaults.set(self.syncCardMetric, forKey: Self.syncCardMetricKey)
        defaults.set(self.compactMode, forKey: Self.compactModeKey)
        defaults.set(self.globalHotKeyEnabled, forKey: Self.globalHotKeyKey)
        defaults.set(self.alertsEnabled, forKey: Self.alertsEnabledKey)
        defaults.set(self.alertThresholdPercent, forKey: Self.alertThresholdKey)
        defaults.set(self.appLanguage.rawValue, forKey: Self.languageKey)
        defaults.set(self.geminiSource.rawValue, forKey: Self.geminiSourceKey)
        defaults.set(self.providerOrder.map(\.rawValue), forKey: Self.orderKey)
    }

    // MARK: - Cache

    private func persistCache() {
        // Persist clean lastGood snapshots without transient warning strings.
        let clean = self.providerOrder.compactMap { id -> ProviderSnapshot? in
            guard self.enabledProviders.contains(id), var snap = self.lastGood[id] else { return nil }
            snap.warning = nil
            snap.errorDetail = nil
            return snap
        }
        guard let data = try? JSONEncoder().encode(clean) else { return }
        UserDefaults.standard.set(data, forKey: Self.cacheKey)
    }

    private func restoreCache() {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let cached = try? JSONDecoder().decode([ProviderSnapshot].self, from: data)
        else { return }
        let enabledCached = cached.filter { self.enabledProviders.contains($0.id) }
        self.lastGood = Dictionary(uniqueKeysWithValues: enabledCached.map { ($0.id, $0) })
        self.snapshots = enabledCached.map { snapshot in
            var copy = snapshot
            copy.warning = L10n.t("显示上次缓存的数据，正在刷新…", "Showing cached data, refreshing…")
            return copy
        }
        self.sortSnapshots()
    }

    /// Deterministic sample data for offscreen UI rendering / screenshots.
    func loadDemoSnapshots(now: Date = Date()) {
        func reset(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

        self.snapshots = [
            ProviderSnapshot(
                id: .claude,
                plan: "Max 20x",
                account: "you@example.com",
                state: .ok,
                windows: [
                    QuotaWindow(id: "demo-claude-5h", label: "5 小时窗口", usedPercent: 42,
                                windowMinutes: 300, resetsAt: reset(2 * 3600 + 14 * 60)),
                    QuotaWindow(id: "demo-claude-weekly", label: "每周额度", usedPercent: 68,
                                windowMinutes: 10_080, resetsAt: reset(3 * 86400 + 5 * 3600)),
                    QuotaWindow(id: "demo-claude-fable", label: "Fable 每周", usedPercent: 81,
                                windowMinutes: 10_080, resetsAt: reset(3 * 86400 + 5 * 3600)),
                ],
                updatedAt: now),
            ProviderSnapshot(
                id: .codex,
                plan: "Plus",
                account: "you@example.com",
                state: .ok,
                windows: [
                    QuotaWindow(id: "demo-codex-5h", label: "5 小时窗口", usedPercent: 22,
                                windowMinutes: 300, resetsAt: reset(3 * 3600 + 41 * 60)),
                    QuotaWindow(id: "demo-codex-weekly", label: "每周额度", usedPercent: 61,
                                windowMinutes: 10_080, resetsAt: reset(4 * 86400 + 2 * 3600),
                                note: "可用重置券 ×2"),
                ],
                updatedAt: now),
            ProviderSnapshot(
                id: .gemini,
                plan: "Google AI Pro",
                account: "you@example.com",
                state: .ok,
                windows: [
                    QuotaWindow(id: "demo-gemini-pro", label: "Pro（每日）", usedPercent: 60,
                                windowMinutes: 1440, resetsAt: reset(16 * 3600),
                                note: "gemini-3-pro-preview"),
                    QuotaWindow(id: "demo-gemini-flash", label: "Flash（每日）", usedPercent: 10,
                                windowMinutes: 1440, resetsAt: reset(16 * 3600)),
                ],
                updatedAt: now),
            ProviderSnapshot(
                id: .antigravity,
                plan: "Google AI Pro",
                account: "you@example.com",
                state: .ok,
                windows: [
                    QuotaWindow(id: "demo-ag-5h", label: "Gemini · 5 小时", usedPercent: 24,
                                windowMinutes: 300, resetsAt: reset(4 * 3600 + 17 * 60)),
                    QuotaWindow(id: "demo-ag-weekly", label: "Gemini · 每周", usedPercent: 7,
                                windowMinutes: 10_080, resetsAt: reset(6 * 86400 + 23 * 3600)),
                    QuotaWindow(id: "demo-ag-claude", label: "Claude/GPT · 每周", usedPercent: 100,
                                windowMinutes: 10_080, resetsAt: reset(3 * 86400 + 19 * 3600)),
                ],
                updatedAt: now),
        ]
        self.lastRefresh = now
    }
}
