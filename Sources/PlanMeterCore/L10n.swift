import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var isEnglish: Bool {
        switch self {
        case .zhHans: return false
        case .en: return true
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }

    public var label: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

/// Process-wide lightweight localization helper (works across GUI, CLI, and tests
/// without requiring `.lproj` bundle lookups, and supports live language switching).
public enum L10n {
    private static let lock = NSLock()
    private static var currentOverride: AppLanguage = {
        if let raw = UserDefaults.standard.string(forKey: "planmeter.language"),
           let lang = AppLanguage(rawValue: raw)
        {
            return lang
        }
        return .system
    }()

    public static var language: AppLanguage {
        get {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.currentOverride
        }
        set {
            self.lock.lock()
            self.currentOverride = newValue
            self.lock.unlock()
        }
    }

    public static var isEnglish: Bool {
        self.language.isEnglish
    }

    public static func t(_ zh: String, _ en: String) -> String {
        self.isEnglish ? en : zh
    }

    public static func t(_ zh: String, _ en: String, language: AppLanguage) -> String {
        language.isEnglish ? en : zh
    }
}

/// Semantic version parser & comparator (e.g. "v0.4.0", "0.3.10").
public struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if let dash = text.firstIndex(of: "-") {
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var description: String {
        "\(self.major).\(self.minor).\(self.patch)"
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}
