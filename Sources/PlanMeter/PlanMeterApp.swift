import AppKit
import Combine
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let store = UsageStore()
    private let launchAtLogin = LaunchAtLoginController()
    private let hotKeyManager = GlobalHotKeyManager()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var cancellables = Set<AnyCancellable>()
    private var hasStatusImage = false
    private var globalClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?

    private struct StatusPresentation: Equatable {
        var readout: MenuBarReadout
        var tooltip: String
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        self.store.start()

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem.autosaveName = "com.answer.planmeter.statusItem"
        if let button = self.statusItem.button {
            let symbol = self.gaugeImage(remainingPercent: nil)
            self.hasStatusImage = symbol != nil
            button.image = symbol
            button.imagePosition = .imageLeading
            if symbol == nil { button.title = "PM" }
            button.target = self
            button.action = #selector(self.statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "PlanMeter — AI 套餐额度"
        }

        self.popover = NSPopover()
        self.popover.contentSize = NSSize(width: 380, height: 520)
        self.popover.behavior = .transient
        self.popover.animates = true
        self.popover.delegate = self

        let rootView = PopoverView(
            onPreferredHeightChange: { [weak self] height in
                self?.updatePopoverHeight(height)
            },
            onClosePopover: { [weak self] in
                self?.popover.performClose(nil)
            })
            .environmentObject(self.store)
            .environmentObject(self.launchAtLogin)

        self.popover.contentViewController = NSHostingController(rootView: rootView)

        self.bindStatusItem()
        self.bindGlobalHotKey()
        self.diagnoseStatusItemIfRequested()

        // A cold launch by the user should visibly show the panel; login items
        // or explicit --background launches stay quiet in the menu bar.
        let launchedAsLoginItem = Self.wasLaunchedAsLoginItem()
        let background = launchedAsLoginItem
            || CommandLine.arguments.contains("--background")
            || ProcessInfo.processInfo.environment["PLANMETER_BACKGROUND"] == "1"
        if !background {
            let delay: TimeInterval = ProcessInfo.processInfo.environment["PLANMETER_OPEN_ON_LAUNCH"] == "1"
                ? 1.2
                : 0.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.openPopover()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        self.stopDismissMonitors()
        self.hotKeyManager.unregister()
        self.store.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Double-clicking the app in Finder / Launchpad while it is already running
    /// lands here. Without this, a menu-bar-only app appears to "do nothing".
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        self.openPopover()
        return true
    }

    func popoverWillShow(_ notification: Notification) {
        self.launchAtLogin.sync()
        self.store.refreshIfStale()
        self.startDismissMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        self.stopDismissMonitors()
    }

    /// `NSPopover.behavior = .transient` alone often misses clicks in other apps
    /// for `LSUIElement` accessory apps. Monitor outside clicks and app resign
    /// while the popover is visible, and remove monitors as soon as it closes.
    private func startDismissMonitors() {
        self.stopDismissMonitors()

        self.globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown])
        { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopoverIfShown()
            }
        }

        self.resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main)
        { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopoverIfShown()
            }
        }
    }

    private func stopDismissMonitors() {
        if let monitor = self.globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            self.globalClickMonitor = nil
        }
        if let observer = self.resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            self.resignActiveObserver = nil
        }
    }

    private func closePopoverIfShown() {
        guard self.popover.isShown else { return }
        self.popover.performClose(nil)
    }

    private func bindGlobalHotKey() {
        self.store.$globalHotKeyEnabled
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.hotKeyManager.setEnabled(enabled) { [weak self] in
                    self?.togglePopover()
                }
            }
            .store(in: &self.cancellables)
    }

    // MARK: - Precise Status Item Binding

    private func bindStatusItem() {
        let a = Publishers.CombineLatest4(
            self.store.$snapshots,
            self.store.$enabledProviders,
            self.store.$menuBarDisplayMode,
            self.store.$menuBarPinnedProvider)
        let b = Publishers.CombineLatest4(
            self.store.$menuBarMetric,
            self.store.$menuBarShowProviderTag,
            self.store.$providerOrder,
            self.store.$appLanguage)

        let c = Publishers.CombineLatest(
            self.store.$menuBarLowestProviders,
            self.store.$antigravityQuotaScope)

        Publishers.CombineLatest3(a, b, c)
            .map { groupA, groupB, groupC -> StatusPresentation in
                // Use the emitted tuple values directly because `@Published`
                // fires during `willSet`, before `self.store.*` holds the new value.
                let (snapshots, enabledProviders, mode, pinned) = groupA
                let (metric, showTag, order, language) = groupB
                let (lowestProviders, agScope) = groupC
                let now = Date()
                let readout = MenuBarFormatter.readout(
                    snapshots: snapshots,
                    enabledProviders: enabledProviders,
                    providerOrder: order,
                    mode: mode,
                    pinnedProvider: pinned,
                    includedProviders: lowestProviders,
                    antigravityScope: agScope,
                    metric: metric,
                    showProviderTag: showTag,
                    now: now)
                let tooltip = UsageStore.formatTooltip(
                    snapshots: snapshots,
                    enabledProviders: enabledProviders,
                    providerOrder: order,
                    metric: metric,
                    antigravityScope: agScope,
                    language: language,
                    now: now)
                return StatusPresentation(readout: readout, tooltip: tooltip)
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] presentation in
                self?.applyStatusPresentation(presentation)
            }
            .store(in: &self.cancellables)
    }

    private func applyStatusPresentation(_ presentation: StatusPresentation) {
        guard let button = self.statusItem.button else { return }

        if !presentation.readout.miniBars.isEmpty {
            self.hasStatusImage = true
            button.image = MenuBarIconRenderer.miniBarsImage(samples: presentation.readout.miniBars)
            button.title = ""
        } else {
            if let symbol = self.gaugeImage(remainingPercent: presentation.readout.remainingPercent) {
                self.hasStatusImage = true
                button.image = symbol
            }
            if let text = presentation.readout.text {
                button.title = " \(text)"
            } else {
                button.title = self.hasStatusImage ? "" : "PM"
            }
        }

        button.toolTip = presentation.tooltip
    }

    private func gaugeImage(remainingPercent: Int?) -> NSImage? {
        let symbolName: String
        if let rem = remainingPercent {
            switch rem {
            case ...15: symbolName = "gauge.with.dots.needle.0percent"
            case ...40: symbolName = "gauge.with.dots.needle.33percent"
            case ...65: symbolName = "gauge.with.dots.needle.50percent"
            case ...85: symbolName = "gauge.with.dots.needle.67percent"
            default: symbolName = "gauge.with.dots.needle.100percent"
            }
        } else {
            symbolName = "gauge.with.dots.needle.50percent"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "PlanMeter")
            ?? NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "PlanMeter")
            ?? NSImage(systemSymbolName: "gauge", accessibilityDescription: "PlanMeter")
        image?.isTemplate = true
        return image
    }

    // MARK: - Popover & Context Menu

    private func updatePopoverHeight(_ preferredHeight: CGFloat) {
        let clamped = min(max(preferredHeight.rounded(.up), 260), 640)
        if abs(self.popover.contentSize.height - clamped) >= 4 {
            self.popover.contentSize = NSSize(width: 380, height: clamped)
        }
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            self.showContextMenu()
        } else {
            self.togglePopover()
        }
    }

    private func togglePopover() {
        if self.popover.isShown {
            self.popover.performClose(nil)
        } else {
            self.openPopover()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: L10n.t("打开面板", "Open Panel"), action: #selector(self.openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let refresh = NSMenuItem(title: L10n.t("立即刷新全部", "Refresh All"), action: #selector(self.refreshFromMenu), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: L10n.t("退出 PlanMeter", "Quit PlanMeter"), action: #selector(self.quitFromMenu), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        self.statusItem.menu = menu
        self.statusItem.button?.performClick(nil)
        self.statusItem.menu = nil
    }

    @objc private func openFromMenu() {
        self.openPopover()
    }

    @objc private func refreshFromMenu() {
        self.store.refresh(force: true)
    }

    @objc private func quitFromMenu() {
        NSApp.terminate(nil)
    }

    private func openPopover() {
        guard let button = self.statusItem.button else { return }
        self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        self.popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem))?.booleanValue == true
    }

    /// Prints status-item geometry when PLANMETER_DIAG=1, then exits. Useful
    /// for diagnosing menu-bar visibility without Screen Recording permission.
    private func diagnoseStatusItemIfRequested() {
        guard ProcessInfo.processInfo.environment["PLANMETER_DIAG"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            let button = self.statusItem.button
            let frame = button?.window?.frame ?? .zero
            let screen = button?.window?.screen?.frame ?? .zero
            let line = "statusItem.isVisible=\(self.statusItem.isVisible) "
                + "buttonWindow=\(frame) screen=\(screen) "
                + "hasImage=\(self.hasStatusImage) title=\(button?.title ?? "nil")\n"
            FileHandle.standardError.write(Data(line.utf8))
            exit(0)
        }
    }
}

@main
struct PlanMeterMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared

        if let previewPath = ProcessInfo.processInfo.environment["PLANMETER_RENDER_PREVIEW"] {
            let ok = PreviewRenderer.render(to: previewPath)
            FileHandle.standardError.write(Data((ok ? "rendered \(previewPath)\n" : "render failed\n").utf8))
            exit(ok ? 0 : 1)
        }

        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
