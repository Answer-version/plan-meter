import Foundation

/// The vendors PlanMeter knows how to read.
public enum ProviderID: String, CaseIterable, Codable, Sendable {
    case claude
    case codex
    case gemini
    case antigravity

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        }
    }

    public var shortTag: String {
        switch self {
        case .claude: return "CL"
        case .codex: return "CX"
        case .gemini: return "GM"
        case .antigravity: return "AG"
        }
    }

    public var loginHint: String {
        switch self {
        case .claude:
            return L10n.t("打开 Claude Code 并完成登录", "Open Claude Code and sign in")
        case .codex:
            return L10n.t("运行 codex 并完成 ChatGPT 登录", "Run codex and sign in with ChatGPT")
        case .gemini:
            return L10n.t("登录 Gemini App（gemini.google.com）或运行 gemini 完成 Google 登录", "Sign in to Gemini App (gemini.google.com) or run gemini CLI")
        case .antigravity:
            return L10n.t("打开 Antigravity 完成 Google 登录", "Open Antigravity and sign in with Google")
        }
    }
}

public enum ProviderState: String, Codable, Sendable {
    /// Live quota data came back from the vendor.
    case ok
    /// Credentials are missing or expired.
    case needsLogin
    /// The account uses an auth mode this app cannot read (e.g. API key / Vertex AI).
    case unsupported
    /// Credentials exist but the request failed.
    case error
}

/// One rate-limit / quota window, e.g. Claude's 5-hour session or Codex's weekly window.
public struct QuotaWindow: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    /// 0...100
    public var usedPercent: Double
    /// Length of the quota window in minutes, when the vendor reports it.
    /// Used to draw the time-pace overlay and to derive the window start.
    public var windowMinutes: Int?
    public var resetsAt: Date?
    /// Small extra line, e.g. "$3.20 / $20.00".
    public var note: String?
    /// Whether this window participates in menu bar summary calculations.
    /// Overage / pay-as-you-go budgets set this to false so they don't skew
    /// the plan's remaining percentage.
    public var countsTowardSummary: Bool
    /// Optional quota pool/group identifier (e.g. "gemini" vs "claude_gpt" for Antigravity).
    public var group: String?

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        windowMinutes: Int? = nil,
        resetsAt: Date? = nil,
        note: String? = nil,
        countsTowardSummary: Bool = true,
        group: String? = nil)
    {
        self.id = id
        self.label = label
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.note = note
        self.countsTowardSummary = countsTowardSummary
        self.group = group
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, usedPercent, windowMinutes, resetsAt, note, countsTowardSummary, group
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.label = try container.decode(String.self, forKey: .label)
        self.usedPercent = min(max(try container.decode(Double.self, forKey: .usedPercent), 0), 100)
        self.windowMinutes = try container.decodeIfPresent(Int.self, forKey: .windowMinutes)
        self.resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.countsTowardSummary = try container.decodeIfPresent(Bool.self, forKey: .countsTowardSummary) ?? true
        self.group = try container.decodeIfPresent(String.self, forKey: .group)
    }

    public var usedFraction: Double {
        min(max(self.usedPercent / 100.0, 0), 1)
    }

    /// Start of the current quota window. Derived from the reset time and the
    /// known window length because none of the vendor APIs expose the start.
    public func startsAt() -> Date? {
        guard let reset = self.resetsAt, let minutes = self.windowMinutes else { return nil }
        return reset.addingTimeInterval(-Double(minutes) * 60)
    }

    /// How much of the window's *time* has elapsed, 0...1.
    /// This is what the thin overlay behind the usage bar represents: if usage
    /// fill is ahead of the marker, you're burning quota faster than the clock.
    public func elapsedFraction(now: Date = Date()) -> Double? {
        guard let start = self.startsAt(), let reset = self.resetsAt else { return nil }
        let total = reset.timeIntervalSince(start)
        guard total > 0 else { return nil }
        let elapsed = now.timeIntervalSince(start) / total
        return min(max(elapsed, 0), 1)
    }

    /// Positive means quota is being burned faster than time is passing.
    public func paceDelta(now: Date = Date()) -> Double? {
        guard let elapsed = self.elapsedFraction(now: now) else { return nil }
        return self.usedFraction - elapsed
    }

    public func secondsUntilReset(now: Date = Date()) -> Int? {
        guard let reset = self.resetsAt else { return nil }
        return Int(reset.timeIntervalSince(now).rounded())
    }

    public func isExpired(now: Date = Date()) -> Bool {
        guard let reset = self.resetsAt else { return false }
        return reset <= now
    }
}

public struct ProviderSnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: ProviderID
    public var name: String
    /// Real plan tier as reported by the vendor, e.g. "Max 20x", "Pro", "Plus".
    public var plan: String?
    public var account: String?
    public var state: ProviderState
    public var windows: [QuotaWindow]
    public var message: String?
    /// Optional technical detail (e.g. HTTP status / error snippet) kept separate
    /// from the primary user-facing message.
    public var errorDetail: String?
    /// Non-fatal note, e.g. "showing cached data after a refresh failure".
    public var warning: String?
    /// Earliest recommended retry time when rate-limited (HTTP 429).
    public var retryAfter: Date?
    public var updatedAt: Date

    public init(
        id: ProviderID,
        name: String? = nil,
        plan: String? = nil,
        account: String? = nil,
        state: ProviderState,
        windows: [QuotaWindow] = [],
        message: String? = nil,
        errorDetail: String? = nil,
        warning: String? = nil,
        retryAfter: Date? = nil,
        updatedAt: Date = Date())
    {
        self.id = id
        self.name = name ?? id.displayName
        self.plan = plan
        self.account = account
        self.state = state
        self.windows = windows
        self.message = message
        self.errorDetail = errorDetail
        self.warning = warning
        self.retryAfter = retryAfter
        self.updatedAt = updatedAt
    }

    /// Lowest remaining percentage across active summary windows, for the menu bar readout.
    public var lowestRemainingPercent: Int? {
        self.lowestRemainingPercent(now: Date())
    }

    public func lowestRemainingPercent(
        now: Date,
        windowFilter: ((QuotaWindow) -> Bool)? = nil) -> Int?
    {
        guard let used = self.highestUsedPercent(now: now, windowFilter: windowFilter) else { return nil }
        return Int((100 - used).rounded())
    }

    public func highestUsedPercent(
        now: Date = Date(),
        windowFilter: ((QuotaWindow) -> Bool)? = nil) -> Double?
    {
        let scoped = self.windows.filter { window in
            window.countsTowardSummary && (windowFilter?(window) ?? true)
        }
        let activeSummary = scoped.filter { !$0.isExpired(now: now) }
        if let maxUsed = activeSummary.map(\.usedPercent).max() {
            return maxUsed
        }
        // If all windows have expired reset timestamps, avoid reporting stale cached numbers.
        if scoped.allSatisfy({ $0.resetsAt != nil }) {
            return nil
        }
        return scoped.map(\.usedPercent).max()
    }
}

public enum AntigravityQuotaScope: String, CaseIterable, Codable, Sendable {
    case all
    case gemini
    case claudeGPT = "claude_gpt"

    public var label: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .gemini: return "Gemini"
        case .claudeGPT: return "Claude/GPT"
        }
    }

    public func matches(_ window: QuotaWindow) -> Bool {
        switch self {
        case .all:
            return true
        case .gemini:
            if let group = window.group { return group == "gemini" }
            return window.label.lowercased().contains("gemini")
        case .claudeGPT:
            if let group = window.group { return group == "claude_gpt" }
            let lower = window.label.lowercased()
            return lower.contains("claude") || lower.contains("gpt")
        }
    }
}

public enum GeminiSource: String, CaseIterable, Codable, Sendable {
    case auto
    case app
    case cli

    public var label: String {
        switch self {
        case .auto: return L10n.t("自动", "Auto")
        case .app: return "Gemini App"
        case .cli: return "Gemini CLI"
        }
    }
}

public enum MenuBarDisplayMode: String, CaseIterable, Codable, Sendable {
    case lowest
    case pinned
    case miniBars
    case iconOnly

    public var label: String {
        self.label(metric: .remaining, language: L10n.language)
    }

    public func label(metric: MenuBarMetric, language: AppLanguage = L10n.language) -> String {
        switch self {
        case .lowest:
            switch metric {
            case .remaining: return L10n.t("最低剩余", "Lowest Left", language: language)
            case .used: return L10n.t("最高已用", "Highest Used", language: language)
            }
        case .pinned: return L10n.t("指定厂商", "Pinned", language: language)
        case .miniBars: return L10n.t("迷你水位图", "Mini Bars", language: language)
        case .iconOnly: return L10n.t("仅图标", "Icon Only", language: language)
        }
    }
}

public struct MiniBarSample: Equatable, Sendable {
    public var id: ProviderID
    /// 0...1 remaining fraction, nil when unavailable/error.
    public var remainingFraction: Double?

    public init(id: ProviderID, remainingFraction: Double?) {
        self.id = id
        self.remainingFraction = remainingFraction
    }
}

public enum MenuBarMetric: String, CaseIterable, Codable, Sendable {
    case remaining
    case used

    public var label: String {
        switch self {
        case .remaining: return L10n.t("剩余 %", "Left %")
        case .used: return L10n.t("已用 %", "Used %")
        }
    }
}

public struct MenuBarReadout: Equatable, Sendable {
    public var text: String?
    public var remainingPercent: Int?
    public var hasIssue: Bool
    public var miniBars: [MiniBarSample]

    public init(
        text: String?,
        remainingPercent: Int?,
        hasIssue: Bool,
        miniBars: [MiniBarSample] = [])
    {
        self.text = text
        self.remainingPercent = remainingPercent
        self.hasIssue = hasIssue
        self.miniBars = miniBars
    }
}

public enum MenuBarFormatter {
    public static func gaugeSymbolName(remainingPercent: Int?) -> String {
        guard let rem = remainingPercent else {
            return "gauge.with.dots.needle.50percent"
        }
        switch rem {
        case ...15: return "gauge.with.dots.needle.0percent"
        case ...40: return "gauge.with.dots.needle.33percent"
        case ...65: return "gauge.with.dots.needle.50percent"
        case ...85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    public static func readout(
        snapshots: [ProviderSnapshot],
        enabledProviders: Set<ProviderID>,
        providerOrder: [ProviderID] = ProviderID.allCases,
        mode: MenuBarDisplayMode,
        pinnedProvider: ProviderID,
        includedProviders: Set<ProviderID>? = nil,
        antigravityScope: AntigravityQuotaScope = .all,
        metric: MenuBarMetric,
        showProviderTag: Bool,
        now: Date = Date()) -> MenuBarReadout
    {
        let enabledSnapshots = snapshots.filter { enabledProviders.contains($0.id) }
        let hasIssue = enabledSnapshots.contains { $0.state != .ok || $0.warning != nil }

        func remaining(for snapshot: ProviderSnapshot) -> Int? {
            if snapshot.id == .antigravity, antigravityScope != .all {
                return snapshot.lowestRemainingPercent(now: now, windowFilter: antigravityScope.matches)
            }
            return snapshot.lowestRemainingPercent(now: now)
        }

        let effectiveIncluded: Set<ProviderID> = {
            if let includedProviders {
                let intersection = includedProviders.intersection(enabledProviders)
                return intersection.isEmpty ? enabledProviders : intersection
            }
            return enabledProviders
        }()

        let bars: [MiniBarSample] = providerOrder
            .filter { effectiveIncluded.contains($0) }
            .map { id in
                let rem = enabledSnapshots
                    .first(where: { $0.id == id })
                    .flatMap(remaining(for:))
                return MiniBarSample(
                    id: id,
                    remainingFraction: rem.map { Double($0) / 100.0 })
            }

        let target: (id: ProviderID, remaining: Int)?
        switch mode {
        case .iconOnly:
            let lowest = enabledSnapshots
                .compactMap { s -> (ProviderID, Int)? in
                    guard let rem = remaining(for: s) else { return nil }
                    return (s.id, rem)
                }
                .min { $0.1 < $1.1 }
            return MenuBarReadout(
                text: nil,
                remainingPercent: lowest?.1,
                hasIssue: hasIssue,
                miniBars: [])

        case .miniBars:
            let scopedSnapshots = enabledSnapshots.filter { effectiveIncluded.contains($0.id) }
            let lowest = scopedSnapshots
                .compactMap { s -> (ProviderID, Int)? in
                    guard let rem = remaining(for: s) else { return nil }
                    return (s.id, rem)
                }
                .min { $0.1 < $1.1 }
            return MenuBarReadout(
                text: nil,
                remainingPercent: lowest?.1,
                hasIssue: hasIssue,
                miniBars: bars)

        case .pinned:
            if let snap = enabledSnapshots.first(where: { $0.id == pinnedProvider }),
               let rem = remaining(for: snap)
            {
                target = (snap.id, rem)
            } else {
                // Keep a clear placeholder instead of silently looking like Icon Only.
                let placeholder = showProviderTag ? "\(pinnedProvider.shortTag) --" : "--"
                return MenuBarReadout(text: placeholder, remainingPercent: nil, hasIssue: true)
            }

        case .lowest:
            let scopedSnapshots = enabledSnapshots.filter { effectiveIncluded.contains($0.id) }
            target = scopedSnapshots
                .compactMap { s -> (ProviderID, Int)? in
                    guard let rem = remaining(for: s) else { return nil }
                    return (s.id, rem)
                }
                .min { $0.1 < $1.1 }
        }

        guard let target else {
            return MenuBarReadout(text: "--", remainingPercent: nil, hasIssue: hasIssue)
        }

        let value: Int
        switch metric {
        case .remaining: value = target.remaining
        case .used: value = max(0, min(100, 100 - target.remaining))
        }

        let text = showProviderTag ? "\(target.id.shortTag) \(value)%" : "\(value)%"
        return MenuBarReadout(text: text, remainingPercent: target.remaining, hasIssue: hasIssue)
    }
}

/// Pure alert transition evaluator (kept in Core so it is unit-tested).
public struct QuotaAlertEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case highUsage
        case resetRecovered
    }

    public var id: String
    public var providerID: ProviderID
    public var providerName: String
    public var windowLabel: String
    public var usedPercent: Int
    public var kind: Kind

    public init(
        id: String,
        providerID: ProviderID,
        providerName: String,
        windowLabel: String,
        usedPercent: Int,
        kind: Kind)
    {
        self.id = id
        self.providerID = providerID
        self.providerName = providerName
        self.windowLabel = windowLabel
        self.usedPercent = usedPercent
        self.kind = kind
    }

    public var title: String {
        switch self.kind {
        case .highUsage:
            return L10n.t("\(self.providerName) 额度预警", "\(self.providerName) Quota Alert")
        case .resetRecovered:
            return L10n.t("\(self.providerName) 额度已重置", "\(self.providerName) Quota Reset")
        }
    }

    public var body: String {
        let label = Format.windowLabel(self.windowLabel)
        let rem = max(0, 100 - self.usedPercent)
        switch self.kind {
        case .highUsage:
            return L10n.t(
                "\(label) 已用 \(self.usedPercent)%（仅剩 \(rem)%）",
                "\(label) is at \(self.usedPercent)% used (\(rem)% left)")
        case .resetRecovered:
            return L10n.t(
                "\(label) 已重置，当前剩余 \(rem)%",
                "\(label) has reset — \(rem)% available")
        }
    }
}

public enum QuotaAlertEvaluator {
    /// Compares a provider's previous and newly fetched `.ok` snapshots and returns
    /// deduplicated alert events for threshold crossings and post-exhaustion resets.
    public static func evaluate(
        previous: ProviderSnapshot?,
        current: ProviderSnapshot,
        thresholdPercent: Int,
        alreadyNotifiedKeys: inout Set<String>) -> [QuotaAlertEvent]
    {
        guard current.state == .ok else { return [] }
        let threshold = Double(min(max(thresholdPercent, 50), 99))
        var events: [QuotaAlertEvent] = []

        for window in current.windows where window.countsTowardSummary {
            let cycleTag = window.resetsAt.map { String(Int($0.timeIntervalSince1970 / 60)) } ?? "none"
            let prevWindow = previous?.windows.first(where: { $0.id == window.id })

            // 1. Threshold crossing (or first observed high usage on a fresh live fetch
            // after we have a previous baseline for this provider).
            let warnKey = "warn:\(current.id.rawValue):\(window.id):\(cycleTag):\(thresholdPercent)"
            if window.usedPercent >= threshold,
               let prevWindow,
               prevWindow.usedPercent < threshold,
               alreadyNotifiedKeys.insert(warnKey).inserted
            {
                events.append(QuotaAlertEvent(
                    id: warnKey,
                    providerID: current.id,
                    providerName: current.name,
                    windowLabel: window.label,
                    usedPercent: Int(window.usedPercent.rounded()),
                    kind: .highUsage))
            }

            // 2. Reset recovery: window was heavily used (>= 80%) and just reset
            // to low usage (<= 15%) with a significant drop (>= 50%).
            if let prevWindow,
               prevWindow.usedPercent >= 80,
               window.usedPercent <= 15,
               (prevWindow.usedPercent - window.usedPercent) >= 50
            {
                let resetKey = "reset:\(current.id.rawValue):\(window.id):\(cycleTag)"
                if alreadyNotifiedKeys.insert(resetKey).inserted {
                    events.append(QuotaAlertEvent(
                        id: resetKey,
                        providerID: current.id,
                        providerName: current.name,
                        windowLabel: window.label,
                        usedPercent: Int(window.usedPercent.rounded()),
                        kind: .resetRecovered))
                }
            }
        }

        return events
    }
}

public enum QuotaParseError: LocalizedError, Sendable {
    case invalidResponse(String)
    case missingFields(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidResponse(detail): return "响应格式无法解析：\(detail)"
        case let .missingFields(detail): return "响应缺少字段：\(detail)"
        }
    }
}

/// Pure helpers for the user-configurable provider order, kept in Core so they
/// are covered by the standalone smoke tests.
public enum ProviderOrder {
    /// De-duplicates and appends any newly added providers at the end.
    public static func normalized(_ ids: [ProviderID]) -> [ProviderID] {
        var result: [ProviderID] = []
        for id in ids where !result.contains(id) {
            result.append(id)
        }
        for id in ProviderID.allCases where !result.contains(id) {
            result.append(id)
        }
        return result
    }

    public static func moving(_ ids: [ProviderID], id: ProviderID, by offset: Int) -> [ProviderID] {
        var result = normalized(ids)
        guard let index = result.firstIndex(of: id) else { return result }
        let target = index + offset
        guard target >= 0, target < result.count, target != index else { return result }
        result.remove(at: index)
        result.insert(id, at: target)
        return result
    }

    public static func moving(
        _ ids: [ProviderID],
        source: ProviderID,
        before target: ProviderID) -> [ProviderID]
    {
        guard source != target else { return normalized(ids) }
        var result = normalized(ids)
        guard let from = result.firstIndex(of: source) else { return result }
        result.remove(at: from)
        guard let to = result.firstIndex(of: target) else { return result }
        result.insert(source, at: to)
        return result
    }
}
