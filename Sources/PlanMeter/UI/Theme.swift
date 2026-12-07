import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha)
    }
}

enum ProviderStyle {
    static func accent(for id: ProviderID) -> Color {
        switch id {
        case .claude: return Color(hex: 0xD97757)
        case .codex: return Color(hex: 0x10A37F)
        case .gemini: return Color(hex: 0x4285F4)
        case .antigravity: return Color(hex: 0x8B5CF6)
        }
    }

    static func symbol(for id: ProviderID) -> String {
        switch id {
        case .claude: return "asterisk"
        case .codex: return "terminal"
        case .gemini: return "sparkles"
        case .antigravity: return "atom"
        }
    }

    static func barColor(used: Double, accent: Color) -> Color {
        if used >= 0.9 { return Color(hex: 0xE5484D) }
        if used >= 0.75 { return Color(hex: 0xF5A524) }
        return accent
    }

    static func stateColor(_ state: ProviderState) -> Color {
        switch state {
        case .ok: return .secondary
        case .needsLogin: return Color(hex: 0xF5A524)
        case .unsupported: return Color(hex: 0x8B8B8F)
        case .error: return Color(hex: 0xE5484D)
        }
    }
}

struct BrandMark: View {
    let id: ProviderID

    var body: some View {
        let accent = ProviderStyle.accent(for: id)
        ZStack {
            Circle()
                .fill(accent.opacity(0.14))
                .frame(width: 30, height: 30)
            Image(systemName: ProviderStyle.symbol(for: id))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
        }
    }
}

struct PlanBadge: View {
    let text: String
    let accent: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(accent.opacity(0.14), in: Capsule())
            .foregroundStyle(accent)
            .lineLimit(1)
    }
}
