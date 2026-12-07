import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @ObservedObject var updateChecker: UpdateChecker
    let onClose: () -> Void

    private let intervalOptions = [2, 5, 10, 15, 30]
    private let alertThresholdOptions = [80, 85, 90, 95]

    @State private var showManualCookie = false
    @State private var manualCookieInput = ""
    @State private var geminiConnected = false

    private var lang: AppLanguage { self.store.appLanguage }
    private func t(_ zh: String, _ en: String) -> String { L10n.t(zh, en, language: self.lang) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: self.onClose) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(self.t("返回 (Esc)", "Back (Esc)"))

                Text(self.t("设置", "Settings"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section(self.t("显示的厂商与顺序", "Providers & Order")) {
                        VStack(spacing: 0) {
                            ForEach(Array(self.store.providerOrder.enumerated()), id: \.element) { index, id in
                                HStack(spacing: 7) {
                                    Image(systemName: "line.3.horizontal")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 12)
                                        .help(self.t("拖动调整顺序", "Drag to reorder"))
                                        .draggable(id.rawValue)

                                    Image(systemName: ProviderStyle.symbol(for: id))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(ProviderStyle.accent(for: id))
                                        .frame(width: 16)

                                    Text(id.displayName)
                                        .font(.system(size: 12))
                                        .opacity(self.store.enabledProviders.contains(id) ? 1 : 0.45)

                                    Spacer(minLength: 4)

                                    self.orderButton(
                                        systemName: "chevron.up",
                                        disabled: index == 0)
                                    {
                                        self.store.moveProvider(id, by: -1)
                                    }

                                    self.orderButton(
                                        systemName: "chevron.down",
                                        disabled: index == self.store.providerOrder.count - 1)
                                    {
                                        self.store.moveProvider(id, by: 1)
                                    }

                                    Toggle("", isOn: self.binding(for: id))
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.mini)
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                                .dropDestination(for: String.self) { items, _ in
                                    guard let raw = items.first,
                                          let source = ProviderID(rawValue: raw)
                                    else { return false }
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        self.store.moveProvider(source, before: id)
                                    }
                                    return true
                                }

                                if index < self.store.providerOrder.count - 1 {
                                    Divider().opacity(0.35)
                                }
                            }

                            Divider().opacity(0.35)
                            HStack {
                                Text(self.t("拖动左侧手柄或用箭头调整，顺序会同步到面板。", "Drag handles or use arrows to reorder cards."))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Button(self.t("恢复默认", "Reset")) {
                                    self.store.resetProviderOrder()
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10))
                            }
                            .padding(.top, 6)
                        }
                    }

                    section(self.t("菜单栏显示", "Menu Bar")) {
                        HStack {
                            Text(self.t("显示方式", "Display Mode"))
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.menuBarDisplayMode) {
                                ForEach(MenuBarDisplayMode.allCases, id: \.self) { mode in
                                    Text(mode.label(metric: self.store.menuBarMetric, language: self.lang)).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 118)
                            .controlSize(.small)
                        }

                        if self.store.menuBarDisplayMode == .lowest || self.store.menuBarDisplayMode == .miniBars {
                            let activeSelectedCount = self.store.menuBarLowestProviders
                                .intersection(self.store.enabledProviders)
                                .count
                            VStack(alignment: .leading, spacing: 6) {
                                Text(self.store.menuBarDisplayMode == .miniBars
                                    ? self.t("显示在水位图中的厂商", "Providers in Mini Bars")
                                    : self.t("参与统计的厂商", "Included Providers"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    ForEach(self.store.providerOrder, id: \.self) { id in
                                        let enabled = self.store.enabledProviders.contains(id)
                                        let selected = self.store.menuBarLowestProviders.contains(id) && enabled
                                        let isLastSelected = selected && activeSelectedCount <= 1
                                        let accent = ProviderStyle.accent(for: id)
                                        Button(action: {
                                            guard enabled else { return }
                                            if self.store.menuBarLowestProviders.contains(id) {
                                                // Keep at least one enabled provider selected.
                                                guard activeSelectedCount > 1 else { return }
                                                self.store.menuBarLowestProviders.remove(id)
                                            } else {
                                                self.store.menuBarLowestProviders.insert(id)
                                            }
                                        }) {
                                            HStack(spacing: 4) {
                                                Image(systemName: selected ? "checkmark" : ProviderStyle.symbol(for: id))
                                                    .font(.system(size: 8.5, weight: .semibold))
                                                Text(id == .antigravity ? "AG" : id.displayName)
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                selected ? accent.opacity(0.16) : Color.primary.opacity(0.05),
                                                in: Capsule())
                                            .overlay(
                                                Capsule().strokeBorder(
                                                    selected ? accent.opacity(0.45) : Color.primary.opacity(0.08),
                                                    lineWidth: 0.5))
                                            .foregroundStyle(selected ? accent : .secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .opacity(enabled ? 1 : 0.35)
                                        .disabled(!enabled || isLastSelected)
                                    }
                                }
                            }
                        }

                        if self.store.menuBarDisplayMode == .pinned {
                            HStack {
                                Text(self.t("指定厂商", "Pinned Provider"))
                                    .font(.system(size: 12))
                                Spacer()
                                Picker("", selection: self.$store.menuBarPinnedProvider) {
                                    ForEach(self.store.providerOrder, id: \.self) { id in
                                        let off = !self.store.enabledProviders.contains(id)
                                        Text(off ? "\(id.displayName) (\(self.t("未启用", "Off")))" : id.displayName)
                                            .tag(id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 118)
                                .controlSize(.small)
                            }

                            if let pinnedHint = self.pinnedStatusHint {
                                Text(pinnedHint)
                                    .font(.system(size: 10))
                                    .foregroundStyle(ProviderStyle.stateColor(.needsLogin))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if self.shouldShowAntigravityScopePicker {
                            HStack {
                                Text(self.t("Antigravity 统计组", "Antigravity Pool"))
                                    .font(.system(size: 12))
                                Spacer()
                                Picker("", selection: self.$store.antigravityQuotaScope) {
                                    ForEach(AntigravityQuotaScope.allCases, id: \.self) { scope in
                                        Text(scope.label).tag(scope)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 118)
                                .controlSize(.small)
                            }
                        }

                        HStack {
                            Text(self.t("百分比口径", "Metric"))
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.menuBarMetric) {
                                ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                                    Text(metric.label).tag(metric)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 118)
                            .controlSize(.small)
                        }

                        if self.store.menuBarDisplayMode == .lowest || self.store.menuBarDisplayMode == .pinned {
                            Toggle(isOn: self.$store.menuBarShowProviderTag) {
                                Text(self.t("显示厂商简称（如 CL 58%）", "Show provider tag (e.g. CL 58%)"))
                                    .font(.system(size: 12))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        }

                        Toggle(isOn: self.$store.syncCardMetric) {
                            Text(self.t("面板卡片同步使用该口径", "Sync metric with popover cards"))
                                .font(.system(size: 12))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Divider().opacity(0.35)
                        HStack {
                            Text(self.t("菜单栏实时预览", "Live Preview"))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            self.menuBarPreviewCapsule
                        }
                    }

                    section(self.t("Gemini 额度来源", "Gemini Source")) {
                        HStack {
                            Text(self.t("数据源", "Source"))
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.geminiSource) {
                                ForEach(GeminiSource.allCases, id: \.self) { source in
                                    Text(source.label).tag(source)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 118)
                            .controlSize(.small)
                        }

                        if self.store.geminiSource != .cli {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(self.geminiConnected ? Color(hex: 0x10A37F) : Color.secondary.opacity(0.35))
                                    .frame(width: 6, height: 6)
                                Text(self.geminiConnected
                                    ? self.t("Gemini App 已连接", "Gemini App connected")
                                    : self.t("Gemini App 未登录", "Gemini App not signed in"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(self.geminiConnected
                                    ? self.t("重新登录", "Re-sign in")
                                    : self.t("登录 Gemini App", "Sign in"))
                                {
                                    self.store.openGeminiLogin()
                                }
                                .controlSize(.small)

                                if self.geminiConnected {
                                    Button(self.t("清除", "Clear")) {
                                        self.store.clearGeminiWebSession()
                                        self.geminiConnected = false
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                }
                            }

                            DisclosureGroup(self.t("手动粘贴 Cookie（可选）", "Paste Cookie Manually (Optional)"), isExpanded: self.$showManualCookie) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(self.t(
                                        "在浏览器打开 gemini.google.com/usage 后，从开发者工具复制 Request Header 里的 Cookie 值：",
                                        "Open gemini.google.com/usage in your browser and copy the Cookie request header from DevTools:"))
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.tertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    SecureField(self.t("粘贴 Cookie 内容…", "Paste Cookie header…"), text: self.$manualCookieInput)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                    HStack {
                                        Spacer()
                                        Button(self.t("保存并读取", "Save & Sync")) {
                                            let value = self.manualCookieInput
                                            self.manualCookieInput = ""
                                            self.store.saveGeminiManualCookie(value)
                                            self.geminiConnected = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            self.showManualCookie = false
                                        }
                                        .controlSize(.small)
                                        .disabled(self.manualCookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    }
                                }
                                .padding(.top, 4)
                            }
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        } else {
                            Text(self.t(
                                "Gemini CLI 模式读取 ~/.gemini/oauth_creds.json 的每日额度（不支持 API Key）。",
                                "Gemini CLI reads daily quotas from ~/.gemini/oauth_creds.json (API keys unsupported)."))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    section(self.t("通知提醒", "Notifications")) {
                        Toggle(isOn: self.$store.alertsEnabled) {
                            Text(self.t("额度预警与重置回血通知", "Low-quota & reset recovery alerts"))
                                .font(.system(size: 12))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        if self.store.alertsEnabled {
                            HStack {
                                Text(self.t("预警阈值", "Alert Threshold"))
                                    .font(.system(size: 12))
                                Spacer()
                                Picker("", selection: self.$store.alertThresholdPercent) {
                                    ForEach(self.alertThresholdOptions, id: \.self) { pct in
                                        Text(self.t("已用 \(pct)%", "\(pct)% used")).tag(pct)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 104)
                                .controlSize(.small)
                            }
                            if let hint = self.store.notifier.authorizationHint {
                                Text(hint)
                                    .font(.system(size: 10))
                                    .foregroundStyle(ProviderStyle.stateColor(.needsLogin))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    section(self.t("常规与刷新", "General & Refresh")) {
                        HStack {
                            Text(self.t("界面语言", "Language"))
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.appLanguage) {
                                ForEach(AppLanguage.allCases, id: \.self) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 118)
                            .controlSize(.small)
                        }

                        Divider().opacity(0.35)

                        Toggle(isOn: self.launchAtLoginBinding) {
                            Text(self.t("登录 macOS 时自动启动", "Launch at macOS login"))
                                .font(.system(size: 12))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        if let hint = self.launchAtLogin.statusHint {
                            Text(hint)
                                .font(.system(size: 10))
                                .foregroundStyle(ProviderStyle.stateColor(.needsLogin))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Toggle(isOn: self.$store.globalHotKeyEnabled) {
                            Text(self.t("全局快捷键 ⌥⌘P 呼出/收起面板", "Global shortcut ⌥⌘P to toggle panel"))
                                .font(.system(size: 12))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Toggle(isOn: self.$store.compactMode) {
                            Text(self.t("面板紧凑模式", "Compact popover mode"))
                                .font(.system(size: 12))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Divider().opacity(0.35)

                        HStack {
                            Text(self.t("自动刷新间隔", "Refresh Interval"))
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.refreshMinutes) {
                                ForEach(self.intervalOptions, id: \.self) { minutes in
                                    Text(self.t("\(minutes) 分钟", "\(minutes) min")).tag(minutes)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 104)
                            .controlSize(.small)
                        }
                    }

                    section(self.t("关于与更新", "About & Updates")) {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("PlanMeter v\(self.updateChecker.currentVersionString)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Link("GitHub", destination: URL(string: "https://github.com/Answer-version/plan-meter")!)
                                    .font(.system(size: 10.5))
                            }

                            HStack(spacing: 8) {
                                self.updateStatusView
                                Spacer()
                                Button(self.t("检查更新", "Check Updates")) {
                                    self.updateChecker.checkNow()
                                }
                                .controlSize(.small)
                                .disabled(self.updateChecker.state == .checking)
                            }

                            Divider().opacity(0.35)

                            Text(self.t(
                                "PlanMeter 直接读取本机的登录凭据，向各厂商自己的账户接口查询套餐额度。令牌仅在内存中使用，不会上传到任何第三方服务。",
                                "PlanMeter reads local credentials directly and queries each vendor's own endpoint. Tokens stay in memory and are never uploaded."))
                            Text(self.t(
                                "凭据优先通过系统 security 工具读取，通常不会弹窗；若弹出授权框请点“始终允许”。",
                                "Keychain access uses macOS security CLI with a 5s timeout. Click \"Always Allow\" if prompted."))
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
        }
        .onAppear {
            self.launchAtLogin.sync()
            Task { @MainActor in
                self.geminiConnected = await GeminiWebSession.hasActiveSession()
            }
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch self.updateChecker.state {
        case .idle:
            Text(self.t("每 24 小时自动检查 GitHub Releases", "Auto-checks GitHub Releases every 24h"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(self.t("正在检查…", "Checking…"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Text(self.t("已是最新版本", "Up to date"))
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: 0x10A37F))
        case let .updateAvailable(info):
            HStack(spacing: 6) {
                Text(self.t("发现 \(info.tagName)", "New: \(info.tagName)"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x4285F4))
                Link(self.t("前往下载", "Download"), destination: info.releaseURL)
                    .font(.system(size: 10))
            }
        case let .failed(reason):
            Text(self.t("检查失败：\(reason)", "Check failed: \(reason)"))
                .font(.system(size: 10))
                .foregroundStyle(ProviderStyle.stateColor(.error))
                .lineLimit(2)
        }
    }

    private var shouldShowAntigravityScopePicker: Bool {
        guard self.store.enabledProviders.contains(.antigravity) else { return false }
        switch self.store.menuBarDisplayMode {
        case .pinned:
            return self.store.menuBarPinnedProvider == .antigravity
        case .lowest, .miniBars:
            return self.store.menuBarLowestProviders.contains(.antigravity)
        case .iconOnly:
            return true
        }
    }

    private var pinnedStatusHint: String? {
        let pinned = self.store.menuBarPinnedProvider
        if !self.store.enabledProviders.contains(pinned) {
            return self.t("\(pinned.displayName) 当前未启用，菜单栏将显示占位符。", "\(pinned.displayName) is disabled — menu bar shows placeholder.")
        }
        let snap = self.store.snapshots.first(where: { $0.id == pinned })
        let rem: Int? = {
            guard let snap else { return nil }
            if snap.id == .antigravity, self.store.antigravityQuotaScope != .all {
                return snap.lowestRemainingPercent(now: Date(), windowFilter: self.store.antigravityQuotaScope.matches)
            }
            return snap.lowestRemainingPercent(now: Date())
        }()
        if rem == nil {
            return self.t("\(pinned.displayName) 当前暂无可用额度数据（请先完成登录或刷新）。", "\(pinned.displayName) has no active quota data yet.")
        }
        return nil
    }

    @ViewBuilder
    private var menuBarPreviewCapsule: some View {
        let readout = self.store.menuBarReadout()
        HStack(spacing: 4) {
            if self.store.menuBarDisplayMode == .miniBars, !readout.miniBars.isEmpty {
                Image(nsImage: MenuBarIconRenderer.miniBarsImage(samples: readout.miniBars))
            } else {
                Image(systemName: MenuBarFormatter.gaugeSymbolName(remainingPercent: readout.remainingPercent))
                    .font(.system(size: 10))
                if let text = readout.text {
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                } else {
                    Text(self.t("仅图标", "Icon Only"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { self.launchAtLogin.isEnabled },
            set: { self.launchAtLogin.setEnabled($0) })
    }

    private func binding(for id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { self.store.enabledProviders.contains(id) },
            set: { enabled in
                if enabled {
                    self.store.enabledProviders.insert(id)
                } else {
                    self.store.enabledProviders.remove(id)
                }
            })
    }

    private func orderButton(
        systemName: String,
        disabled: Bool,
        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(disabled ? 0.25 : 1)
        .disabled(disabled)
    }

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content) -> some View
    {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .tracking(0.4)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.035)))
        }
    }
}
