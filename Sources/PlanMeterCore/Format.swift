import Foundation

public enum Format {
    /// "2 小时 14 分后重置", "3 天后重置", "即将重置"
    public static func resetCountdown(seconds: Int?) -> String {
        guard let seconds else { return "重置时间未知" }
        if seconds <= 0 { return "即将重置" }
        let minutes = seconds / 60
        if minutes < 1 { return "不到 1 分钟后重置" }
        if minutes < 60 { return "\(minutes) 分钟后重置" }
        let hours = minutes / 60
        let restMinutes = minutes % 60
        if hours < 24 {
            return restMinutes > 0 ? "\(hours) 小时 \(restMinutes) 分后重置" : "\(hours) 小时后重置"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours > 0 ? "\(days) 天 \(restHours) 小时后重置" : "\(days) 天后重置"
    }

    /// Compact countdown for dense rows: "2h 14m", "3d 2h", "4m".
    public static func compactCountdown(seconds: Int?) -> String {
        guard let seconds else { return "—" }
        if seconds <= 0 { return "0m" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(max(minutes, 1))m" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours > 0 ? "\(days)d \(restHours)h" : "\(days)d"
    }

    public static func updatedAgo(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(Int(now.timeIntervalSince(date)), 0)
        if seconds < 10 { return "刚刚更新" }
        if seconds < 60 { return "\(seconds) 秒前更新" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前更新" }
        return "\(seconds / 3600) 小时前更新"
    }

    public static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    /// Formats the absolute local reset moment concisely:
    /// same day -> "19:05", tomorrow -> "明天 08:00", within 7 days -> "周四 12:00", else "12/15 12:00".
    public static func resetClockTime(
        _ date: Date?,
        now: Date = Date(),
        calendar: Calendar = .current) -> String?
    {
        guard let date else { return nil }
        let hm = DateFormatter()
        hm.locale = Locale(identifier: "zh_CN")
        hm.timeZone = calendar.timeZone
        hm.dateFormat = "HH:mm"
        let clock = hm.string(from: date)

        if calendar.isDate(date, inSameDayAs: now) {
            return clock
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow)
        {
            return "明天 \(clock)"
        }
        let delta = date.timeIntervalSince(now)
        if delta > 0, delta < 6.5 * 86_400 {
            let weekday = calendar.component(.weekday, from: date)
            let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            if weekday >= 1, weekday <= names.count {
                return "\(names[weekday - 1]) \(clock)"
            }
        }
        let md = DateFormatter()
        md.locale = Locale(identifier: "zh_CN")
        md.timeZone = calendar.timeZone
        md.dateFormat = "MM/dd HH:mm"
        return md.string(from: date)
    }

    public struct PaceStatus: Equatable, Sendable {
        public let text: String
        public let isFast: Bool
    }

    /// Compares quota consumption against elapsed window time.
    /// Returns nil very early in a window (< 5% elapsed) to avoid noisy percentages.
    public static func paceStatus(usedFraction: Double, elapsedFraction: Double?) -> PaceStatus? {
        guard let elapsed = elapsedFraction, elapsed >= 0.05, elapsed < 0.995 else { return nil }
        let delta = usedFraction - elapsed
        let pct = Int((abs(delta) * 100).rounded())
        if delta >= 0.08 {
            return PaceStatus(text: "偏快 +\(pct)%", isFast: true)
        }
        if delta <= -0.08 {
            return PaceStatus(text: "富余 \(pct)%", isFast: false)
        }
        return PaceStatus(text: "持平", isFast: false)
    }

    /// Human plan labels. Vendors use machine-ish identifiers; this keeps the
    /// real tier (Max 20x / Pro / Plus / Business ...) readable.
    public static func claudePlan(subscriptionType: String?, rateLimitTier: String?) -> String? {
        func words(_ text: String?) -> [String] {
            (text ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }

        func base(_ text: String?) -> String? {
            let w = words(text)
            if w.contains("max") { return "Max" }
            if w.contains("pro") { return "Pro" }
            if w.contains("team") { return "Team" }
            if w.contains("enterprise") { return "Enterprise" }
            if w.contains("ultra") { return "Ultra" }
            return nil
        }

        guard let plan = base(subscriptionType) ?? base(rateLimitTier) else { return nil }
        if plan == "Max" {
            let w = words(rateLimitTier)
            if let index = w.firstIndex(of: "max"), w.indices.contains(index + 1) {
                let multiplier = w[index + 1]
                if multiplier.hasSuffix("x"), Int(multiplier.dropLast()) != nil {
                    return "Max \(multiplier)"
                }
            }
        }
        return plan
    }

    public static func codexPlan(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "business": return "Business"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "free": return "Free"
        case "edu": return "Edu"
        default:
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    public static func geminiPlan(tierID: String?, paidTierName: String?, hostedDomain: String?) -> String? {
        if let paidTierName, !paidTierName.isEmpty { return paidTierName }
        switch tierID {
        case "standard-tier": return "Paid"
        case "legacy-tier": return "Legacy"
        case "free-tier":
            return hostedDomain != nil ? "Workspace" : "Free"
        default:
            return nil
        }
    }

    public static func antigravityPlan(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Antigravity ", "antigravity "] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        return value.isEmpty ? nil : value
    }
}
