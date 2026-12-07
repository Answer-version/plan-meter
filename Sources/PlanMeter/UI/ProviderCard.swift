import AppKit
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

struct ProviderCard: View {
    let snapshot: ProviderSnapshot
    let now: Date
    let isRefreshing: Bool
    var compact: Bool = false
    var metric: MenuBarMetric = .used
    var language: AppLanguage = L10n.language
    var primaryActionTitle: String? = nil
    var onPrimaryAction: (() -> Void)? = nil
    let onRefresh: () -> Void

    @State private var copiedDiagnostic = false

    private var accent: Color {
        ProviderStyle.accent(for: snapshot.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.compact ? 8 : 11) {
            header

            if snapshot.state == .ok, !snapshot.windows.isEmpty {
                VStack(alignment: .leading, spacing: self.compact ? 8 : 13) {
                    ForEach(snapshot.windows) { window in
                        WindowRow(
                            window: window,
                            now: now,
                            accent: accent,
                            compact: self.compact,
                            metric: self.metric,
                            language: self.language)
                    }
                }
            } else {
                stateBlock
            }

            if let warning = snapshot.warning {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 9.5))
                        .padding(.top, 1)
                    Text(warning)
                        .font(.system(size: 10))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let detail = snapshot.errorDetail, !detail.isEmpty {
                        copyDiagnosticButton(detail: detail)
                    }
                }
                .foregroundStyle(ProviderStyle.stateColor(.needsLogin))
            }
        }
        .padding(self.compact ? 9 : 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035)))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }

    private var header: some View {
        HStack(spacing: 9) {
            BrandMark(id: snapshot.id)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(snapshot.name)
                        .font(.system(size: 13, weight: .semibold))
                    if let plan = snapshot.plan {
                        PlanBadge(text: plan, accent: accent)
                    }
                }
                if !self.compact, let account = snapshot.account, !account.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 8.5))
                        Text(account)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Text(Format.updatedAgo(snapshot.updatedAt, now: now, language: self.language))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)

                if self.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 16, height: 16)
                } else {
                    Button(action: self.onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("仅刷新 \(snapshot.name)", "Refresh \(snapshot.name)", language: self.language))
                }
            }
        }
    }

    private var stateBlock: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: stateSymbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ProviderStyle.stateColor(snapshot.state))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                Text(snapshot.message ?? fallbackMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if let primaryActionTitle, let onPrimaryAction {
                        Button(primaryActionTitle, action: onPrimaryAction)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                    if snapshot.state == .needsLogin || snapshot.state == .error {
                        Button(L10n.t("重新检查", "Retry", language: self.language), action: self.onRefresh)
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                    }
                    if let detail = snapshot.errorDetail, !detail.isEmpty {
                        copyDiagnosticButton(detail: detail)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func copyDiagnosticButton(detail: String) -> some View {
        Button(self.copiedDiagnostic
            ? L10n.t("已复制", "Copied", language: self.language)
            : L10n.t("复制诊断", "Copy Debug", language: self.language))
        {
            let text = "[\(snapshot.name)] \(snapshot.state.rawValue)\n\(detail)"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.copiedDiagnostic = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.copiedDiagnostic = false
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 9.5))
        .foregroundStyle(.secondary)
    }

    private var stateSymbol: String {
        switch snapshot.state {
        case .ok: return "checkmark.circle"
        case .needsLogin: return "lock"
        case .unsupported: return "info.circle"
        case .error: return "exclamationmark.triangle"
        }
    }

    private var fallbackMessage: String {
        switch snapshot.state {
        case .ok: return L10n.t("暂无额度窗口。", "No quota windows.", language: self.language)
        case .needsLogin: return L10n.t("需要登录。", "Sign in required.", language: self.language)
        case .unsupported: return L10n.t("当前登录方式不支持读取套餐额度。", "Current auth mode does not expose plan quotas.", language: self.language)
        case .error: return L10n.t("读取失败。", "Failed to load.", language: self.language)
        }
    }
}

private struct WindowRow: View {
    let window: QuotaWindow
    let now: Date
    let accent: Color
    let compact: Bool
    let metric: MenuBarMetric
    let language: AppLanguage

    private var barColor: Color {
        ProviderStyle.barColor(used: window.usedFraction, accent: accent)
    }

    private var metricLabel: String {
        switch self.metric {
        case .used:
            return L10n.t(
                "\(Format.percent(window.usedPercent)) 已用",
                "\(Format.percent(window.usedPercent)) used",
                language: self.language)
        case .remaining:
            let rem = max(0, 100 - window.usedPercent)
            return L10n.t(
                "\(Format.percent(rem)) 剩余",
                "\(Format.percent(rem)) left",
                language: self.language)
        }
    }

    private var resetLabel: String {
        let countdown = Format.resetCountdown(seconds: window.secondsUntilReset(now: now), language: self.language)
        if let clock = Format.resetClockTime(window.resetsAt, now: now, language: self.language),
           (window.secondsUntilReset(now: now) ?? 0) > 0
        {
            return "\(countdown) · \(clock)"
        }
        return countdown
    }

    var body: some View {
        let elapsed = window.elapsedFraction(now: now)
        let pace = Format.paceStatus(usedFraction: window.usedFraction, elapsedFraction: elapsed, language: self.language)

        VStack(alignment: .leading, spacing: self.compact ? 3.5 : 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.windowLabel(window.label, language: self.language))
                    .font(.system(size: self.compact ? 11 : 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(self.metricLabel)
                    .font(.system(size: self.compact ? 11 : 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(window.usedFraction >= 0.75 ? barColor : .primary)
            }

            QuotaBar(
                usedFraction: window.usedFraction,
                elapsedFraction: elapsed,
                color: barColor)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(self.resetLabel, systemImage: "clock")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if let elapsed {
                    HStack(spacing: 3) {
                        Text(L10n.t("时间 \(Format.percent(elapsed * 100))", "Time \(Format.percent(elapsed * 100))", language: self.language))
                            .foregroundStyle(.tertiary)
                        if let pace {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(pace.text)
                                .foregroundStyle(pace.isFast ? Color(hex: 0xE58A1E) : .secondary)
                        }
                    }
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .lineLimit(1)
                }
            }

            if !self.compact, let note = window.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

struct PlaceholderCard: View {
    let id: ProviderID
    var language: AppLanguage = L10n.language

    var body: some View {
        HStack(spacing: 9) {
            BrandMark(id: id)
            VStack(alignment: .leading, spacing: 2) {
                Text(id.displayName)
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.t("读取中…", "Loading…", language: self.language))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ProgressView()
                .controlSize(.small)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035)))
    }
}
