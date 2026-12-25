import XCTest
@testable import StatBar

@MainActor
final class StatMonitorTests: XCTestCase {
    private let ethernet = InterfaceIdentity(transport: .ethernet, displayName: "Ethernet")
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testFanReadsStayOffTheIdleDetailRound() {
        XCTAssertTrue(StatMonitor.shouldReadFans(popoverVisible: false, hasReadFans: false))
        XCTAssertFalse(StatMonitor.shouldReadFans(popoverVisible: false, hasReadFans: true))
        XCTAssertTrue(StatMonitor.shouldReadFans(popoverVisible: true, hasReadFans: true))
        XCTAssertTrue(StatMonitor.shouldReadFans(popoverVisible: true, hasReadFans: false))
    }

    func testNotificationPreferenceHonorsLaunchOnlyOverrides() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StatBarTests.\(UUID().uuidString)"))
        defer { defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        defaults.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        XCTAssertTrue(StatMonitor.notificationPreference(in: defaults))
        for (value, expected) in [("NO", false), ("YES", true)] {
            defaults.setVolatileDomain(["notificationsEnabled": value], forName: UserDefaults.argumentDomain)
            XCTAssertEqual(StatMonitor.notificationPreference(in: defaults), expected)
        }
        for value in [false, true] {
            defaults.setVolatileDomain(["notificationsEnabled": value], forName: UserDefaults.argumentDomain)
            XCTAssertEqual(StatMonitor.notificationPreference(in: defaults), value)
        }
    }

    // MARK: - Tweaks compact menu bar

    func testCompactPreferenceIsOffUnlessExplicitlyTrue() throws {
        let name = "StatBarTests.Tweaks.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(CompactMenuBarPreference.isEnabled(in: nil))
        XCTAssertFalse(CompactMenuBarPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: CompactMenuBarPreference.key)
        XCTAssertFalse(CompactMenuBarPreference.isEnabled(in: defaults))
        defaults.set(true, forKey: CompactMenuBarPreference.key)
        XCTAssertTrue(CompactMenuBarPreference.isEnabled(in: defaults))
        XCTAssertEqual(CompactMenuBarPreference.suiteName, "com.erole.Tweaks")
        XCTAssertEqual(CompactMenuBarPreference.key, "menuBarMonitor")
        XCTAssertEqual(CompactMenuBarPreference.changedNotification.rawValue, "com.erole.Tweaks.menuBarRulesChanged")
    }

    func testHeavyLoadExpandsOnlyAfterSustainedLoad() {
        var tracker = HeavyLoadTracker()
        tracker.update(cpu: 0.9, gpu: nil, now: start)
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(14))
        XCTAssertFalse(tracker.isExpanded)
        // One quiet sample restarts the clock.
        tracker.update(cpu: 0.6, gpu: nil, now: start.addingTimeInterval(15))
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(16))
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(30))
        XCTAssertFalse(tracker.isExpanded)
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(31))
        XCTAssertTrue(tracker.isExpanded)
    }

    func testHeavyGPULoadAloneExpands() {
        var tracker = HeavyLoadTracker()
        for second in stride(from: 0.0, through: 16, by: 2) {
            tracker.update(cpu: 0.1, gpu: 0.8, now: start.addingTimeInterval(second))
        }
        XCTAssertTrue(tracker.isExpanded)
    }

    func testHeavyLoadCollapsesWithHysteresisAndResets() {
        var tracker = HeavyLoadTracker()
        tracker.update(cpu: 0.8, gpu: nil, now: start)
        tracker.update(cpu: 0.8, gpu: nil, now: start.addingTimeInterval(15))
        XCTAssertTrue(tracker.isExpanded)
        // Between the thresholds it stays expanded indefinitely.
        tracker.update(cpu: 0.6, gpu: 0.55, now: start.addingTimeInterval(20))
        tracker.update(cpu: 0.6, gpu: 0.55, now: start.addingTimeInterval(200))
        XCTAssertTrue(tracker.isExpanded)
        tracker.update(cpu: 0.2, gpu: 0.1, now: start.addingTimeInterval(201))
        tracker.update(cpu: 0.2, gpu: 0.1, now: start.addingTimeInterval(230))
        XCTAssertTrue(tracker.isExpanded)
        tracker.update(cpu: 0.2, gpu: 0.1, now: start.addingTimeInterval(231))
        XCTAssertFalse(tracker.isExpanded)
        // Garbage readings count as idle, and reset forgets a pending crossing.
        tracker.update(cpu: .nan, gpu: .infinity, now: start.addingTimeInterval(240))
        XCTAssertFalse(tracker.isExpanded)
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(300))
        tracker.reset()
        tracker.update(cpu: 0.9, gpu: nil, now: start.addingTimeInterval(316))
        XCTAssertFalse(tracker.isExpanded)
    }

    func testCompactAndExpandedPresentationsKeepAlerts() {
        let compact = MenuBarPresentation.make(cpu: 0.42, gpu: 0.1, layout: .compact, attention: nil)
        XCTAssertEqual(compact.title, "")
        XCTAssertEqual(compact.attention.symbolName(for: compact.reading), "gauge.with.dots.needle.33percent")
        let critical = MenuBarPresentation.make(cpu: 0.42, gpu: nil, layout: .compact, attention: .critical)
        XCTAssertEqual(critical.attention, .critical)
        XCTAssertNotEqual(compact, critical)
        let expanded = MenuBarPresentation.make(cpu: 0.834, gpu: 0.71, layout: .expanded, attention: .warning)
        XCTAssertEqual(expanded.title, "CPU 83%\u{2007} GPU 71%\u{2007}")
        XCTAssertEqual(expanded.attention, .warning)
        XCTAssertNotEqual(expanded.layout, compact.layout)
        XCTAssertEqual(MenuBarPresentation.make(cpu: 1, gpu: nil, layout: .expanded, attention: nil).title,
                       "CPU 100% GPU –\u{2007}\u{2007}")
        XCTAssertEqual(MenuBarPresentation.expandedTitle(cpu: 1, gpu: 1), "CPU 100% GPU 100%")
    }

    func testCompactOffLeavesTheStandardPresentation() {
        let monitor = StatMonitor()
        let standard = MenuBarPresentation.make(cpu: monitor.cpu, memory: monitor.memory?.usedFraction,
                                                reading: monitor.menuBarReading, attention: monitor.attentionLevel,
                                                topInsightID: monitor.alerts.first?.id)
        XCTAssertEqual(monitor.menuBarPresentation.layout, .standard)
        XCTAssertEqual(monitor.menuBarPresentation.title, standard.title)
        XCTAssertEqual(monitor.menuBarPresentation.reading, standard.reading)
        var redraws = 0
        monitor.onSample = { redraws += 1 }
        monitor.compactMenuBar = true
        XCTAssertEqual(monitor.menuBarPresentation.layout, .compact)
        XCTAssertEqual(monitor.menuBarPresentation.title, "")
        monitor.compactMenuBar = true
        monitor.compactMenuBar = false
        XCTAssertEqual(monitor.menuBarPresentation.layout, .standard)
        XCTAssertEqual(redraws, 2, "Only real changes redraw")
    }

    private func networkSample(_ monitor: StatMonitor, interface: String? = "en0", bytes: UInt64?, seconds: Double) {
        monitor.applyNetworkSample(
            route: ActiveRoute(interfaceName: interface, routerAddress: interface == nil ? nil : "192.0.2.1"),
            identity: interface == nil ? nil : ethernet,
            counters: bytes.map { InterfaceCounters(receivedBytes: $0, sentBytes: $0) },
            at: start.addingTimeInterval(seconds)
        )
    }

    func testDisconnectClearsIdentityDetailsAndAdvancesHistory() {
        let monitor = StatMonitor()
        networkSample(monitor, bytes: 100, seconds: 0)
        networkSample(monitor, bytes: 500, seconds: 2)
        monitor.applyNetworkDetails(localAddress: "192.0.2.2", linkSpeed: 1_000_000_000, vpn: (true, "utun5"))
        XCTAssertEqual(monitor.downloadRate, 200)
        XCTAssertNotNil(monitor.network.vpnTunnel)
        networkSample(monitor, interface: nil, bytes: nil, seconds: 4)
        XCTAssertEqual(monitor.network, StatMonitor.NetworkState())
        XCTAssertEqual(monitor.downloadRate, 0)
        XCTAssertEqual(monitor.uploadRate, 0)
        XCTAssertEqual(monitor.downloadHistory.last, 0)
        XCTAssertEqual(monitor.uploadHistory.last, 0)
    }

    func testSessionTotalsCountFromTheRouteBaselineAndResetOnSwitch() {
        let monitor = StatMonitor()
        networkSample(monitor, bytes: 100, seconds: 0)
        XCTAssertEqual(monitor.sessionDownloadBytes, 0)
        XCTAssertEqual(monitor.connectedSince, start)
        networkSample(monitor, bytes: 500, seconds: 2)
        XCTAssertEqual(monitor.sessionDownloadBytes, 400)
        // A missed read (or sampling paused while the displays slept) loses no bytes.
        networkSample(monitor, bytes: nil, seconds: 4)
        networkSample(monitor, bytes: 10_100, seconds: 3_600)
        XCTAssertEqual(monitor.sessionDownloadBytes, 10_000)
        XCTAssertEqual(monitor.sessionUploadBytes, 10_000)
        networkSample(monitor, interface: "en1", bytes: 50, seconds: 3_602)
        XCTAssertEqual(monitor.sessionDownloadBytes, 0)
        XCTAssertEqual(monitor.connectedSince, start.addingTimeInterval(3_602))
    }

    func testInterfaceSwitchAndFailedCounterReadResetRateBaseline() {
        let monitor = StatMonitor()
        networkSample(monitor, bytes: 100, seconds: 0)
        networkSample(monitor, bytes: 500, seconds: 2)
        networkSample(monitor, interface: "en1", bytes: 10_000, seconds: 4)
        XCTAssertEqual(monitor.downloadRate, 0)
        networkSample(monitor, interface: "en1", bytes: 10_200, seconds: 6)
        XCTAssertEqual(monitor.downloadRate, 100)
        networkSample(monitor, interface: "en1", bytes: nil, seconds: 8)
        XCTAssertEqual(monitor.downloadRate, 0)
        networkSample(monitor, interface: "en1", bytes: 50_000, seconds: 10)
        XCTAssertEqual(monitor.downloadRate, 0, "no average spanning an unreadable interval")
        networkSample(monitor, interface: "en1", bytes: 50_600, seconds: 12)
        XCTAssertEqual(monitor.downloadRate, 300)
    }

    func testNetworkHistoryIsBoundedThroughLongDisconnection() {
        let monitor = StatMonitor()
        for tick in 0..<200 {
            networkSample(monitor, interface: nil, bytes: nil, seconds: Double(tick * 2))
        }
        XCTAssertEqual(monitor.downloadHistory.count, StatMonitor.historyLength)
        XCTAssertTrue(monitor.downloadHistory.allSatisfy { $0 == 0 })
    }

    func testInterfaceSwitchLeavesVPNUnknownUntilFreshRead() {
        let monitor = StatMonitor()
        networkSample(monitor, bytes: 100, seconds: 0)
        monitor.applyNetworkDetails(localAddress: nil, linkSpeed: nil, vpn: (true, "utun5"))
        XCTAssertTrue(monitor.vpnStatusKnown)
        networkSample(monitor, interface: "en1", bytes: 200, seconds: 2)
        XCTAssertFalse(monitor.vpnStatusKnown, "a route change is not a confirmed VPN disconnection")
        monitor.applyNetworkDetails(localAddress: nil, linkSpeed: nil, vpn: (false, nil))
        XCTAssertFalse(monitor.vpnStatusKnown)
        monitor.applyNetworkDetails(localAddress: nil, linkSpeed: nil, vpn: (true, "utun5"))
        XCTAssertTrue(monitor.vpnStatusKnown)
        XCTAssertEqual(monitor.network.vpnTunnel, "utun5")
        networkSample(monitor, interface: nil, bytes: nil, seconds: 4)
        XCTAssertTrue(monitor.vpnStatusKnown)
        XCTAssertNil(monitor.network.vpnTunnel)
    }

    func testPausedDetailCannotPublishAndBlockedWorkStaysSingleFlight() async throws {
        let reader = SuspendedDetailReader()
        let monitor = StatMonitor { _ in await reader.read() }
        monitor.setPopoverVisible(true)
        try await waitUntil { await reader.calls == 1 }
        for _ in 0..<10 { monitor.setPopoverVisible(true) }
        monitor.setPaused(true)
        monitor.setPopoverVisible(true)
        let calls = await reader.calls
        XCTAssertEqual(calls, 1)
        await reader.finish(with: snapshot("stale"))
        try await waitUntil { await reader.finished == 1 }
        // Let completion return to the main actor before checking publication.
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(monitor.volumes.isEmpty)
        XCTAssertEqual(monitor.readRate, 0)
        monitor.setPaused(false)
        monitor.setPopoverVisible(true)
        try await waitUntil { await reader.calls == 2 }
        await reader.finish(with: snapshot("fresh"))
        try await waitUntil { monitor.volumes.first?.id == "fresh" }
        monitor.stop()
    }

    func testResumeRejectsPreSleepDetailAndStartsFreshReadAfterItReturns() async throws {
        let reader = SuspendedDetailReader()
        let monitor = StatMonitor { _ in await reader.read() }
        monitor.start()
        try await waitUntil { await reader.calls == 1 }
        let historyCount = monitor.memoryHistory.count
        monitor.start()
        XCTAssertEqual(monitor.memoryHistory.count, historyCount, "start is idempotent")
        monitor.setPaused(true)
        monitor.setPaused(false)
        let calls = await reader.calls
        XCTAssertEqual(calls, 1, "resume cannot pile work onto a blocked OS read")
        await reader.finish(with: snapshot("stale"))
        try await waitUntil { await reader.calls == 2 }
        XCTAssertTrue(monitor.volumes.isEmpty)
        await reader.finish(with: snapshot("fresh"))
        try await waitUntil { monitor.volumes.first?.id == "fresh" }
        XCTAssertEqual(monitor.readRate, 0, "first post-wake sample establishes a new baseline")
        monitor.stop()
    }

    func testPopoverOpenedDuringARoundReadsAgainWithFreshApps() async throws {
        let reader = SuspendedDetailReader()
        let monitor = StatMonitor { request in await reader.read(request) }
        monitor.start()
        try await waitUntil { await reader.calls == 1 }
        monitor.setPopoverVisible(true)
        let calls = await reader.calls
        XCTAssertEqual(calls, 1, "one read at a time")
        var first = snapshot("background")
        first.processes = [ProcessUsage(name: "Old", cpu: 1, memory: 1, count: 1)]
        await reader.finish(with: first)
        try await waitUntil { await reader.calls == 2 }
        let request = await reader.lastRequest
        XCTAssertEqual(request?.popoverVisible, true)
        XCTAssertEqual(request?.refreshProcesses, true, "the background list doesn't satisfy the open popover")
        await reader.finish(with: snapshot("open"))
        monitor.stop()
    }

    func testOnlySystemSleepPausesAndLitDisplaysAlwaysResume() {
        let center = NotificationCenter()
        var displaySleeps = 0
        var states: [Bool] = []
        let observer = SleepObserver(center: center, onDisplaySleep: { displaySleeps += 1 }, onSystemSleep: { states.append($0) })
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertEqual(displaySleeps, 1)
        XCTAssertEqual(states, [], "sampling continues while only the displays sleep")
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(states, [true, false])
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertEqual(states, [true, false, true, false])
        observer.stop()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(states.count, 4)
    }

    func testAppListFromBeforeSleepIsDropped() async throws {
        let reader = SuspendedDetailReader()
        let monitor = StatMonitor { request in await reader.read(request) }
        monitor.start()
        try await waitUntil { await reader.calls == 1 }
        var busy = snapshot("a")
        busy.processes = [ProcessUsage(name: "Renderer", cpu: 900, memory: 1, count: 1)]
        await reader.finish(with: busy)
        try await waitUntil { !monitor.processes.isEmpty }
        monitor.setPaused(true)
        monitor.setPaused(false)
        XCTAssertTrue(monitor.processes.isEmpty)
        monitor.stop()
        await reader.finish(with: snapshot("discarded"))
    }

    func testBlockedDetailStaysSingleFlightPastFormerTimeout() async throws {
        let reader = SuspendedDetailReader()
        let monitor = StatMonitor { _ in await reader.read() }
        monitor.start()
        monitor.setPopoverVisible(true)
        try await waitUntil { await reader.calls == 1 }
        // The original implementation abandoned its slot at 20 seconds and launched
        // another worker. Cross that boundary while normal fast ticks keep running.
        try await Task.sleep(for: .seconds(21))
        monitor.setPopoverVisible(true)
        let calls = await reader.calls
        XCTAssertEqual(calls, 1, "a blocked OS call must retain its worker slot")
        XCTAssertGreaterThan(monitor.memoryHistory.count, 3, "fast sampling must continue")
        monitor.stop()
        await reader.finish(with: snapshot("discarded"))
        try await waitUntil { await reader.finished == calls }
    }

    private func snapshot(_ id: String) -> StatMonitor.DetailSnapshot {
        let volume = VolumeInfo(id: id, name: id, url: URL(filePath: "/"), total: 1_000, available: 500, isInternal: true)
        return StatMonitor.DetailSnapshot(volumes: [volume], totals: (1_000, 2_000))
    }

    private func waitUntil(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("Timed out waiting for detail work", file: file, line: line)
        throw CancellationError()
    }
}

private actor SuspendedDetailReader {
    private var continuations: [CheckedContinuation<StatMonitor.DetailSnapshot?, Never>] = []
    private(set) var calls = 0
    private(set) var finished = 0

    private(set) var lastRequest: StatMonitor.DetailRequest?

    func read(_ request: StatMonitor.DetailRequest? = nil) async -> StatMonitor.DetailSnapshot? {
        calls += 1
        lastRequest = request
        let result = await withCheckedContinuation { continuations.append($0) }
        finished += 1
        return result
    }

    func finish(with snapshot: StatMonitor.DetailSnapshot) {
        for continuation in continuations { continuation.resume(returning: snapshot) }
        continuations = []
    }
}
