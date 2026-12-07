import AppKit
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PopoverView: View {
    @EnvironmentObject private var store: UsageStore
    @EnvironmentObject private var launchAtLogin: LaunchAtLoginController

    var onPreferredHeightChange: ((CGFloat) -> Void)? = nil
    var onClosePopover: (() -> Void)? = nil

    @State private var showSettings = false
    @State private var measuredContentHeight: CGFloat = 460

    private let headerFooterChrome: CGFloat = 94

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let now = context.date
            VStack(spacing: 0) {
                if self.showSettings {
                    SettingsView(store: self.store, launchAtLogin: self.launchAtLogin) {
                        withAnimation(.easeOut(duration: 0.15)) { self.showSettings = false }
                    }
                } else {
                    self.header(now: now)
                    Divider().opacity(0.5)
                    self.content(now: now)
                    Divider().opacity(0.5)
                    self.footer
                }
            }
            .frame(width: 380)
            .frame(maxHeight: .infinity)
            .background(.regularMaterial)
            .background(self.keyboardShortcuts)
        }
        .onChange(of: self.showSettings) { isSettings in
            if isSettings {
                self.onPreferredHeightChange?(560)
            } else {
                self.onPreferredHeightChange?(self.measuredContentHeight + self.headerFooterChrome)
            }
        }
        .onPreferenceChange(ContentHeightKey.self) { height in
            guard height > 0 else { return }
            self.measuredContentHeight = height
            if !self.showSettings {
                self.onPreferredHeightChange?(height + self.headerFooterChrome)
            }
        }
    }

    /// Hidden buttons provide native macOS keyboard shortcuts when the popover is key.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("") { self.store.refresh(force: true) }
                .keyboardShortcut("r", modifiers: .command)
            Button("") {
                withAnimation(.easeOut(duration: 0.15)) {
                    self.showSettings.toggle()
                }
            }
            .keyboardShortcut(",", modifiers: .command)
            Button("") {
                if self.showSettings {
                    withAnimation(.easeOut(duration: 0.15)) { self.showSettings = false }
                } else {
                    self.onClosePopover?()
                }
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0.001)
    }

    private func header(now: Date) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("套餐额度")
                    .font(.system(size: 15, weight: .semibold))
                Text(self.subtitle(now: now))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: {
                withAnimation(.easeOut(duration: 0.15)) {
                    self.store.compactMode.toggle()
                }
            }) {
                Image(systemName: self.store.compactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(self.store.compactMode ? "切换到标准视图" : "切换到紧凑视图")

            if self.store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 22, height: 22)
            } else {
                Button(action: { self.store.refresh(force: true) }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("立即刷新全部 (⌘R)")
            }

            Button(action: { withAnimation(.easeOut(duration: 0.15)) { self.showSettings = true } }) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("设置 (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func subtitle(now: Date) -> String {
        var parts: [String] = ["每 \(self.store.refreshMinutes) 分钟刷新"]
        if let last = self.store.lastRefresh {
            parts.append(Format.updatedAgo(last, now: now))
        } else if self.store.isRefreshing {
            parts.append("正在读取…")
        }
        return parts.joined(separator: " · ")
    }

    private func content(now: Date) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                if self.store.enabledProviders.isEmpty {
                    self.emptyState
                } else {
                    ForEach(self.store.providerOrder, id: \.self) { id in
                        if self.store.enabledProviders.contains(id) {
                            if let snapshot = self.store.snapshots.first(where: { $0.id == id }) {
                                let needsGeminiWebLogin = id == .gemini
                                    && self.store.geminiSource != .cli
                                    && (snapshot.state == .needsLogin
                                        || (snapshot.errorDetail?.contains("google.com/sorry") ?? false))
                                ProviderCard(
                                    snapshot: snapshot,
                                    now: now,
                                    isRefreshing: self.store.isRefreshing(id),
                                    compact: self.store.compactMode,
                                    metric: self.store.syncCardMetric ? self.store.menuBarMetric : .used,
                                    primaryActionTitle: needsGeminiWebLogin ? "登录 Gemini App" : nil,
                                    onPrimaryAction: needsGeminiWebLogin ? {
                                        self.onClosePopover?()
                                        self.store.openGeminiLogin()
                                    } : nil)
                                {
                                    self.store.refresh(provider: id, force: true)
                                }
                            } else {
                                PlaceholderCard(id: id)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
        }
        .frame(maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.tertiary)
            Text("还没有启用任何厂商")
                .font(.system(size: 12, weight: .medium))
            Text("点击右上角齿轮，选择要监控的套餐。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .font(.system(size: 9))
            Text("凭据仅在本机使用，数据不上传")
                .font(.system(size: 9.5))
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
        }
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
