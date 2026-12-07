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
            return "打开 Claude Code 并完成登录"
        case .codex:
            return "运行 codex 并完成 ChatGPT 登录"
        case .gemini:
            return "登录 Gemini App（gemini.google.com）或运行 gemini 完成 Google 登录"
        case .antigravity:
            return "打开 Antigravity 完成 Google 登录"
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

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        windowMinutes: Int? = nil,
        resetsAt: Date? = nil,
        note: String? = nil,
        countsTowardSummary: Bool = true)
    {
        self.id = id
        self.label = label
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.note = note
        self.countsTowardSummary = countsTowardSummary
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, usedPercent, windowMinutes, resetsAt, note, countsTowardSummary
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

    public func lowestRemainingPercent(now: Date) -> Int? {
        guard let used = self.highestUsedPercent(now: now) else { return nil }
        return Int((100 - used).rounded())
    }

    public func highestUsedPercent(now: Date = Date()) -> Double? {
        let activeSummary = self.windows.filter { $0.countsTowardSummary && !$0.isExpired(now: now) }
        if let maxUsed = activeSummary.map(\.usedPercent).max() {
            return maxUsed
        }
        // If all windows have expired reset timestamps, avoid reporting stale cached numbers.
        let summaryWindows = self.windows.filter(\.countsTowardSummary)
        if summaryWindows.allSatisfy({ $0.resetsAt != nil }) {
            return nil
        }
        return summaryWindows.map(\.usedPercent).max()
    }
}

public enum GeminiSource: String, CaseIterable, Codable, Sendable {
    case auto
    case app
    case cli

    public var label: String {
        switch self {
        case .auto: return "自动"
        case .app: return "Gemini App"
        case .cli: return "Gemini CLI"
        }
    }
}

public enum MenuBarDisplayMode: String, CaseIterable, Codable, Sendable {
    case lowest
    case pinned
    case iconOnly

    public var label: String {
        switch self {
        case .lowest: return "最低剩余"
        case .pinned: return "指定厂商"
        case .iconOnly: return "仅图标"
        }
    }
}

public enum MenuBarMetric: String, CaseIterable, Codable, Sendable {
    case remaining
    case used

    public var label: String {
        switch self {
        case .remaining: return "剩余 %"
        case .used: return "已用 %"
        }
    }
}

public struct MenuBarReadout: Equatable, Sendable {
    public var text: String?
    public var remainingPercent: Int?
    public var hasIssue: Bool

    public init(text: String?, remainingPercent: Int?, hasIssue: Bool) {
        self.text = text
        self.remainingPercent = remainingPercent
        self.hasIssue = hasIssue
    }
}

public enum MenuBarFormatter {
    public static func readout(
        snapshots: [ProviderSnapshot],
        enabledProviders: Set<ProviderID>,
        mode: MenuBarDisplayMode,
        pinnedProvider: ProviderID,
        metric: MenuBarMetric,
        showProviderTag: Bool,
        now: Date = Date()) -> MenuBarReadout
    {
        let enabledSnapshots = snapshots.filter { enabledProviders.contains($0.id) }
        let hasIssue = enabledSnapshots.contains { $0.state != .ok || $0.warning != nil }

        let target: (id: ProviderID, remaining: Int)?
        switch mode {
        case .iconOnly:
            let lowest = enabledSnapshots
                .compactMap { s -> (ProviderID, Int)? in
                    guard let rem = s.lowestRemainingPercent(now: now) else { return nil }
                    return (s.id, rem)
                }
                .min { $0.1 < $1.1 }
            return MenuBarReadout(text: nil, remainingPercent: lowest?.1, hasIssue: hasIssue)

        case .pinned:
            if let snap = enabledSnapshots.first(where: { $0.id == pinnedProvider }),
               let rem = snap.lowestRemainingPercent(now: now)
            {
                target = (snap.id, rem)
            } else {
                target = nil
            }

        case .lowest:
            target = enabledSnapshots
                .compactMap { s -> (ProviderID, Int)? in
                    guard let rem = s.lowestRemainingPercent(now: now) else { return nil }
                    return (s.id, rem)
                }
                .min { $0.1 < $1.1 }
        }

        guard let target else {
            return MenuBarReadout(text: nil, remainingPercent: nil, hasIssue: hasIssue)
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
