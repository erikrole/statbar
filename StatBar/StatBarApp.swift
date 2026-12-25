import AppKit
import SwiftUI

/// AppKit entry point. A SwiftUI `App` scene kept a render loop alive with no window,
/// which showed up as WindowServer time while StatBar itself looked idle.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let monitor: StatMonitor
    private let launchMode: AppLaunchMode
    private lazy var launchAtLogin = LaunchAtLoginController(managesService: !launchMode.isDiagnostic)
    private var startupTask: Task<Void, Never>?
    private var popover: NSPopover?
    private var statusItem: NSStatusItem?
    private var outsideClickMonitor: Any?
    private var sleepTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var appliedPresentation: MenuBarPresentation?
    private var statusImages: [String: NSImage] = [:]
    private var measuredLayout: MeasuredLayout?
    private var observesTweaks = false

    /// The status item's width is measured once per reading and layout.
    private struct MeasuredLayout: Equatable {
        var reading: MenuBarReading
        var layout: MenuBarLayout
    }
    /// `NSApplication.delegate` is weak, so the process has to own this.
    private static var retained: AppDelegate?

    private init(launchMode: AppLaunchMode) {
        self.launchMode = launchMode
        if launchMode.isDiagnostic {
            // Argument-domain overrides are process-local; diagnostic runs must
            // not request notification permission or alter saved preferences.
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["notificationsEnabled"] = false
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        monitor = StatMonitor()
        super.init()
    }

    @MainActor
    static func main() {
        let launchMode: AppLaunchMode
        do {
            launchMode = try AppLaunchMode(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("Monitor: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
        let app = NSApplication.shared
        // Headless helpers must not participate in another copy's menu-bar
        // election. This policy is visible through NSRunningApplication.
        // Unit-test hosts sit out too, or the app you open while tests run would quit itself.
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if launchMode.isHeadless || isTestHost { app.setActivationPolicy(.prohibited) }
        let delegate = AppDelegate(launchMode: launchMode)
        retained = delegate
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        switch launchMode {
        case let .snapshot(path, light):
            Task { await snapshotAndExit(to: path, light: light) }
            return
        case let .report(seconds):
            Task { await printReportAndExit(seconds: seconds) }
            return
        case .normal, .measureIdle:
            break
        }
        startupTask = Task { [weak self] in
            guard let self else { return }
            if !launchMode.isDiagnostic {
                guard await ensureSoleInstance(), !Task.isCancelled else { return }
                // Initialize Login Items only after this copy wins the launch.
                _ = launchAtLogin
            }
            // Idle profiles must not depend on a live Tweaks toggle.
            if !launchMode.isDiagnostic { observeTweaksPreference() }
            configureStatusItem()
            monitor.onSample = { [weak self] in self?.updateStatusItemIfNeeded() }
            observeScreenSleep()
            monitor.start()
            if !launchMode.isDiagnostic { AppUpdate.checkOnLaunch() }
        }
    }

    /// One menu bar icon only. Another copy (an installed app next to a build product, or the old
    /// copy still quitting during an update relaunch) gets a short grace period to exit; if it
    /// stays, this copy brings it forward and quits instead of adding a second icon.
    private func ensureSoleInstance() async -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return true }
        let current = NSRunningApplication.current
        let me = AppInstance(processIdentifier: current.processIdentifier, launchDate: current.launchDate)
        func others() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
                !$0.isTerminated && $0.activationPolicy != .prohibited
                    && AppInstance(processIdentifier: $0.processIdentifier, launchDate: $0.launchDate).precedes(me)
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !others().isEmpty, clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return false }
        }
        guard let existing = others().first else { return true }
        existing.activate()
        NSApp.terminate(nil)
        return false
    }

    private func configureStatusItem() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.font = font
        statusItem = item
        updateStatusItemIfNeeded()
    }

    /// Measures the widest contents for one reading and layout. macOS supplies the status item's outer
    /// padding; adding our own made the menu bar pill unnecessarily wide. The width stays
    /// fixed while the reading is unchanged, so changing percentages never move nearby items.
    private func applyStatusItemLength(for presentation: MenuBarPresentation) {
        let reading = presentation.reading
        let measured = MeasuredLayout(reading: reading, layout: presentation.layout)
        guard let item = statusItem, let button = item.button, measuredLayout != measured else { return }
        measuredLayout = measured
        // On macOS 27 fittingSize can stay pinned to the compact width after
        // its first layout. Let AppKit follow the actual title in adaptive mode.
        // Format.menuBarPercent pads each monospaced figure to three places.
        item.length = NSStatusItem.variableLength
        appliedPresentation = nil
        guard presentation.layout == .standard else { return }
        button.title = reading == .iconOnly ? "" : "100%"
        let contentWidth = [MenuBarAttention.none, .warning, .critical].map { attention in
            button.image = statusImage(for: attention, reading: reading)
            return button.fittingSize.width
        }.max() ?? 0
        item.length = ceil(contentWidth)
    }

    /// Clicks in other apps, and only while the popover is up. A monitor left installed
    /// for the life of the process wakes StatBar on every mouse-down in the system.
    private func beginOutsideClickMonitoring() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopoverFromOutsideClick()
            }
        }
    }

    private func endOutsideClickMonitoring() {
        guard let token = outsideClickMonitor else { return }
        NSEvent.removeMonitor(token)
        outsideClickMonitor = nil
    }

    private func closePopoverFromOutsideClick() {
        guard popover?.isShown == true else { return }
        popover?.performClose(nil)
    }

    /// Built on first open. An unshown popover still owns a window.
    private func makePopover() -> NSPopover {
        if let existing = popover { return existing }
        let created = NSPopover()
        created.behavior = .transient
        created.animates = false
        created.delegate = self
        created.contentSize = StatBarView.size
        popover = created
        return created
    }

    /// The SwiftUI popover is built when it opens and torn down when it closes; a hidden
    /// NSHostingController still re-renders on every sample, which cost ~13% CPU.
    private func makePopoverContent() {
        makePopover().contentViewController = NSHostingController(
            rootView: StatBarView(monitor: monitor, launchAtLogin: launchAtLogin)
        )
    }

    /// Tweaks ▸ Menu Bar can switch Monitor to its compact layout. The preference is read
    /// at launch and again whenever Tweaks announces a menu-bar rule change. Delivery is
    /// immediate because AppKit otherwise holds distributed notifications while an
    /// accessory app is inactive, which a menu-bar app almost always is.
    private func observeTweaksPreference() {
        monitor.compactMenuBar = CompactMenuBarPreference.read()
        guard !observesTweaks else { return }
        observesTweaks = true
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(tweaksMenuBarRulesChanged(_:)),
            name: CompactMenuBarPreference.changedNotification, object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func tweaksMenuBarRulesChanged(_ notification: Notification) {
        monitor.compactMenuBar = CompactMenuBarPreference.read()
    }

    private func observeScreenSleep() {
        let center = NSWorkspace.shared.notificationCenter
        sleepTask = Task { [weak self] in
            for await _ in center.notifications(named: NSWorkspace.screensDidSleepNotification) {
                self?.monitor.setPaused(true)
            }
        }
        wakeTask = Task { [weak self] in
            for await _ in center.notifications(named: NSWorkspace.screensDidWakeNotification) {
                self?.monitor.setPaused(false)
            }
        }
    }

    func popoverDidShow(_ notification: Notification) {
        monitor.setPopoverVisible(true)
        beginOutsideClickMonitoring()
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.setPopoverVisible(false)
        popover?.contentViewController = nil
        endOutsideClickMonitoring()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !AppUpdate.isPreparing else { return .terminateCancel }
        if !AppUpdate.isSystemQuit(), UserDefaults.standard.bool(forKey: AppUpdate.installOnQuitKey),
           AppUpdate.updater.prepareForApprovedQuit(completion: { ready in
               sender.reply(toApplicationShouldTerminate: ready)
           }) {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        startupTask?.cancel()
        monitor.stop()
        sleepTask?.cancel()
        wakeTask?.cancel()
        endOutsideClickMonitoring()
        if observesTweaks { DistributedNotificationCenter.default().removeObserver(self) }
    }

    /// The chosen reading beside a gauge, or the Tweaks compact layout. Warnings replace
    /// the gauge with a triangle in every layout.
    /// The button is left alone when the visible reading has not changed.
    private func updateStatusItemIfNeeded() {
        guard let button = statusItem?.button else { return }
        let presentation = monitor.menuBarPresentation
        applyStatusItemLength(for: presentation)
        guard presentation != appliedPresentation else { return }
        let imageChanged = appliedPresentation?.attention != presentation.attention
            || appliedPresentation?.reading != presentation.reading
            || appliedPresentation?.layout != presentation.layout
        appliedPresentation = presentation
        if button.title != presentation.title {
            button.title = presentation.title
        }
        if imageChanged {
            button.image = statusImage(for: presentation.attention, reading: presentation.reading)
        }
        let summary = monitor.accessibilitySummary
        if button.toolTip != summary {
            button.toolTip = summary
            button.setAccessibilityLabel(summary)
        }
    }

    private func statusImage(for attention: MenuBarAttention, reading: MenuBarReading) -> NSImage? {
        let name = attention.symbolName(for: reading)
        if let cached = statusImages[name] { return cached }
        var configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let tint: NSColor? = switch attention {
        case .critical: .systemRed
        case .warning: .systemOrange
        case .none: nil
        }
        if let tint {
            configuration = configuration.applying(NSImage.SymbolConfiguration(hierarchicalColor: tint))
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = tint == nil
        if let image { statusImages[name] = image }
        return image
    }

    /// `StatBar --report` samples for a few seconds, prints every reading and exits.
    private func printReportAndExit(seconds: Double) async {
        monitor.start()
        monitor.setPopoverVisible(true)
        // `--report 75` watches longer, so sustained conditions have time to show.
        try? await Task.sleep(for: .seconds(seconds))
        print(monitor.reportText)
        exit(0)
    }

    /// Process-local overrides: diagnostic runs never touch saved preferences.
    private func setLaunchDefaults(_ keys: [String], to value: Bool) {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in keys { arguments[key] = value }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// `StatBar --snapshot <file.png>` renders the popover after a few samples and exits,
    /// for checking the layout without clicking the menu bar.
    private func snapshotAndExit(to path: String, light: Bool) async {
        if CommandLine.arguments.contains("--snapshot-typical") {
            // An ordinary day with everything collapsed: what the popover opens to.
            setLaunchDefaults(["showCoreDetails", "showMemoryDetails", "showPowerDetails", "showNetworkDetails",
                               "showRecentEvents", "showAllVolumes"], to: false)
            monitor.loadSnapshotFixture(.typical)
        } else if CommandLine.arguments.contains("--snapshot-fixture") {
            // Worst-case states with every disclosure open, without sampling this Mac.
            setLaunchDefaults(["showCoreDetails", "showMemoryDetails", "showPowerDetails", "showNetworkDetails",
                               "showRecentEvents", "showAllVolumes"], to: true)
            monitor.loadSnapshotFixture()
        } else {
            monitor.start()
            monitor.setPopoverVisible(true)
            try? await Task.sleep(for: .seconds(40))
        }
        let scheme: ColorScheme = light ? .light : .dark
        // ImageRenderer can't draw scroll views or AppKit controls, so render the cards alone.
        let view = StatBarView(monitor: monitor, launchAtLogin: launchAtLogin, isSnapshot: true).cards
            .frame(width: 360)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        do {
            guard let rendered = renderer.cgImage, let image = Self.sRGB8(rendered) else {
                throw AppLaunchMode.LaunchError("Could not render the snapshot.")
            }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                throw AppLaunchMode.LaunchError("Could not encode the snapshot as PNG.")
            }
            try data.write(to: URL(filePath: path))
            print("Wrote \(path)")
        } catch {
            FileHandle.standardError.write(Data("Monitor: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
        exit(0)
    }

    /// ImageRenderer may return a wide-gamut, 16-bit HDR image (the app icon is wide gamut),
    /// which viewers show washed out. Snapshots are layout and colour evidence, so flatten
    /// them to plain 8-bit sRGB.
    static func sRGB8(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        let panel = makePopover()
        if panel.isShown {
            panel.performClose(sender)
        } else {
            makePopoverContent()
            panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            panel.contentViewController?.view.window?.makeKey()
        }
    }
}
