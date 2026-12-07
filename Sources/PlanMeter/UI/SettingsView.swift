import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    let onClose: () -> Void

    private let intervalOptions = [2, 5, 10, 15, 30]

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
                .help("返回 (Esc)")

                Text("设置")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("显示的厂商与顺序") {
                        VStack(spacing: 0) {
                            ForEach(Array(self.store.providerOrder.enumerated()), id: \.element) { index, id in
                                HStack(spacing: 7) {
                                    Image(systemName: "line.3.horizontal")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 12)
                                        .help("拖动调整顺序")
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
                                Text("拖动左侧手柄或用箭头调整，顺序会同步到面板。")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Button("恢复默认") {
                                    self.store.resetProviderOrder()
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10))
                            }
                            .padding(.top, 6)
                        }
                    }

                    section("菜单栏显示") {
                        HStack {
                            Text("显示方式")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.menuBarDisplayMode) {
                                ForEach(MenuBarDisplayMode.allCases, id: \.self) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 112)
                            .controlSize(.small)
                        }

                        if self.store.menuBarDisplayMode == .pinned {
                            HStack {
                                Text("指定厂商")
                                    .font(.system(size: 12))
                                Spacer()
                                Picker("", selection: self.$store.menuBarPinnedProvider) {
                                    ForEach(self.store.providerOrder, id: \.self) { id in
                                        Text(id.displayName).tag(id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 112)
                                .controlSize(.small)
                            }
                        }

                        if self.store.menuBarDisplayMode != .iconOnly {
                            HStack {
                                Text("百分比口径")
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

                            Toggle(isOn: self.$store.menuBarShowProviderTag) {
                                Text("显示厂商简称（如 CL 58%）")
                                    .font(.system(size: 12))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        }

                        Divider().opacity(0.35)
                        HStack {
                            Text("菜单栏实时预览")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "gauge.with.dots.needle.50percent")
                                    .font(.system(size: 10))
                                if let text = self.store.menuBarReadout().text {
                                    Text(text)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                } else {
                                    Text("仅图标")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }

                    section("常规与刷新") {
                        Toggle(isOn: self.launchAtLoginBinding) {
                            Text("登录 macOS 时自动启动")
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

                        Divider().opacity(0.35)

                        HStack {
                            Text("自动刷新间隔")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: self.$store.refreshMinutes) {
                                ForEach(self.intervalOptions, id: \.self) { minutes in
                                    Text("\(minutes) 分钟").tag(minutes)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 104)
                            .controlSize(.small)
                        }
                    }

                    section("关于") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("PlanMeter 直接读取本机的登录凭据，向各厂商自己的账户接口查询套餐额度。令牌仅在内存中使用，不会上传到任何第三方服务。")
                            Text("凭据优先通过系统 security 工具读取，通常不会弹窗；若弹出授权框请点“始终允许”。")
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
        }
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
