import CoreGraphics
import XCTest
@testable import StatBar

final class HistoricalRegressionProperties: XCTestCase {
    // 37c8c49: a failed read has no VPN transition. Check every five-reading trace.
    func testVPNEventHistoryIgnoresUnknownSamples() {
        let readings: [Bool?] = [nil, false, true]
        for encoded in 0..<243 {
            var code = encoded
            var previous: Bool?
            var expected: [String] = []
            var engine = InsightEngine()
            var signals = Signals()
            for _ in 0..<5 {
                signals.vpnConnected = readings[code % 3]
                code /= 3
                if let current = signals.vpnConnected {
                    if let previous, current != previous {
                        expected.insert(current ? "GlobalProtect connected" : "GlobalProtect disconnected", at: 0)
                    }
                    previous = current
                }
                engine.update(signals)
                XCTAssertEqual(engine.events.map(\.title), expected, "trace \(encoded)")
                XCTAssertEqual(Set(engine.events.map(\.id)).count, expected.count)
            }
        }
    }

    // 37c8c49: the low-battery latch enters at 20 and releases at 22.
    func testBatteryTransitionsAtEveryPercentageFromBothLatchStates() {
        for initiallyLow in [false, true] {
            for percent in 0...100 {
                var engine = InsightEngine()
                var signals = Signals()
                for value in [initiallyLow ? 20 : 100, percent] {
                    signals.battery = BatterySnapshot(percent: value, isCharging: false, isPluggedIn: false,
                        isFull: false, minutesRemaining: nil, flowWatts: nil, adapterWatts: nil,
                        cycleCount: nil, health: nil)
                    engine.update(signals)
                }
                let expected = percent <= 20 || (initiallyLow && percent == 21)
                XCTAssertEqual(engine.active.contains { $0.id.hasPrefix("battery|") }, expected,
                               "initiallyLow=\(initiallyLow), percent=\(percent)")
            }
        }
    }

    // 8f355b8: shared WebKit services from separate processes belong to one aggregate.
    func testSharedWebKitAttributionIsIndependentOfServiceAndOrder() throws {
        let services = ["WebContent", "Networking", "GPU"]
        for first in services {
            for second in services {
                let rows = "17 2.5 8 com.apple.WebKit.\(first)\n18 3.5 16 com.apple.WebKit.\(second)"
                let groups = ProcessReader.parse(rows)
                XCTAssertEqual(groups.count, 1)
                let group = try XCTUnwrap(groups.first)
                XCTAssertEqual(group.name, "Web content (all apps)")
                XCTAssertEqual(group.count, 2)
                XCTAssertEqual(group.cpu, 6)
                XCTAssertEqual(group.memory, 24 * 1024)
            }
        }
    }

    // b6b224e: counters reset independently of their value at connection time.
    @MainActor
    func testSessionRebasesAfterCounterDropEvenAcrossMissedReads() {
        for baseline: UInt64 in [0, 100, 1_000_000] {
            for drop: UInt64 in [1, 20, 99] {
                let peak = baseline + 100
                let reset = peak - drop
                for (rx, tx) in [(reset, peak + 1), (peak + 1, reset), (reset, reset)] {
                    for missed in [false, true] {
                        let monitor = StatMonitor()
                        var readings: [(UInt64, UInt64)?] = [(baseline, baseline), (peak, peak)]
                        if missed { readings.append(nil) }
                        readings += [(rx, tx), (rx + 7, tx + 11)]
                        for (tick, value) in readings.enumerated() {
                            monitor.applyNetworkSample(route: ActiveRoute(interfaceName: "en0", routerAddress: nil),
                                identity: nil, counters: value.map { InterfaceCounters(receivedBytes: $0.0, sentBytes: $0.1) },
                                at: Date(timeIntervalSince1970: Double(tick)))
                        }
                        XCTAssertEqual(monitor.sessionDownloadBytes, 7)
                        XCTAssertEqual(monitor.sessionUploadBytes, 11)
                    }
                }
            }
        }
    }

    // 37c8c49: exercise both signs and every IEEE exponent, with zero and nonzero mantissas.
    func testSMCFloatDecoderAcrossExponentClasses() {
        let type = FanReader.fourCharCode("flt ")
        for sign: UInt32 in [0, 1] {
            for exponent: UInt32 in 0...255 {
                for mantissa: UInt32 in [0, 1, 0x400000, 0x7fffff] {
                    let bits = (sign << 31) | (exponent << 23) | mantissa
                    let bytes = (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
                    let value = Float(bitPattern: bits)
                    let expected = value.isFinite && value >= 0 ? Double(value) : nil
                    XCTAssertEqual(FanReader.decode(bytes, type: type), expected, "bits=\(bits)")
                }
            }
        }
    }
}

extension HistoricalRegressionProperties {
    // d8dd03c / 2b5e2a8: every candidate sees the same ordering, including missing dates.
    func testInstancePrecedenceIsAStrictTotalOrder() {
        let candidates = [nil, Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1)].flatMap { date in
            [Int32(1), 42, Int32.max].map { AppInstance(processIdentifier: $0, launchDate: date) }
        }
        for a in candidates {
            for b in candidates {
                XCTAssertEqual(a.precedes(b) || b.precedes(a), a != b)
                XCTAssertFalse(a.precedes(b) && b.precedes(a))
                for c in candidates where a.precedes(b) && b.precedes(c) {
                    XCTAssertTrue(a.precedes(c))
                }
            }
        }
    }

    // 97df10f: reset or missing elapsed time must never appear as a transfer.
    func testRateAtCounterAndTimeBoundaries() {
        let counts: [UInt64] = [0, 1, 4_294_967_295, UInt64.max - 1, .max]
        for old in counts {
            for new in counts {
                for elapsed in [-1.0, 0, 0.5, 2, 60] {
                    let actual = counterRate(from: old, to: new, over: elapsed)
                    if new < old || elapsed <= 0 {
                        XCTAssertEqual(actual, 0)
                    } else {
                        XCTAssertEqual(actual, Double(new - old) / elapsed)
                    }
                }
            }
        }
    }

    // 37c8c49: throttling severity may change on every tick without renotifying.
    func testContinuousThrottlingNotifiesOnceAcrossAllSeverityTransitions() {
        for trace in 0..<64 {
            var engine = InsightEngine()
            var signals = Signals()
            for tick in 0..<6 {
                signals.thermal = trace & (1 << tick) == 0 ? .serious : .critical
                signals.now.addTimeInterval(2)
                let newlyActive = engine.update(signals)
                XCTAssertEqual(newlyActive.filter(\.notifies).count, tick == 0 ? 1 : 0)
                XCTAssertEqual(engine.active.filter(\.notifies).count, 1)
            }
        }
    }
}

extension HistoricalRegressionProperties {
    // 2b5e2a8: malformed diagnostic requests may never fall through to an ordinary launch.
    func testDiagnosticArgumentCombinations() throws {
        let modes = [["--report", "1"], ["--snapshot", "/tmp/fixture.png"], ["--measure-idle"]]
        for first in modes {
            for second in modes where first != second {
                XCTAssertThrowsError(try AppLaunchMode(arguments: first + second))
            }
        }
        for seconds in [-1.0, 0, 0.125, 1, 86_399, 86_400, 86_401, .infinity, .nan] {
            let args = ["--report", String(seconds), "-notificationsEnabled", "NO"]
            if seconds > 0 && seconds <= 86_400 {
                let mode = try AppLaunchMode(arguments: args)
                XCTAssertEqual(mode, .report(seconds: seconds))
                XCTAssertTrue(mode.isDiagnostic && mode.isHeadless)
            } else {
                XCTAssertThrowsError(try AppLaunchMode(arguments: args))
            }
        }
    }

    // f05038c: only installed copies may automatically change Login Items.
    func testInstallDirectoryBoundary() {
        for suffix in ["/Monitor.app", "/Utilities/Monitor.app", "/Stat Bar.app"] {
            for root in ["/Applications", "/Applications.old", "/Users/test/Applications", "/tmp/Applications"] {
                let url = URL(filePath: root + suffix)
                XCTAssertEqual(LaunchAtLoginPolicy.isInstalledInApplications(bundleURL: url), root == "/Applications")
            }
        }
    }

    // 37c8c49: pre-sleep grace periods do not carry over to the next wake.
    func testWakeRestartsIndependentOfflineAndGPUGracePeriods() {
        for elapsedBeforeSleep in [0, 19, 20, 119, 120] {
            for elapsedAfterWake in [0, 19, 20, 119, 120] {
                var engine = InsightEngine()
                var signals = Signals()
                signals.now = Date(timeIntervalSince1970: 0)
                signals.online = false
                signals.gpu = 1
                engine.update(signals)
                signals.now.addTimeInterval(Double(elapsedBeforeSleep))
                engine.update(signals)
                engine.resetPending()
                signals.now.addTimeInterval(86_400)
                engine.update(signals)
                signals.now.addTimeInterval(Double(elapsedAfterWake))
                engine.update(signals)
                XCTAssertEqual(engine.active.contains { $0.id == "offline" }, elapsedAfterWake >= 20)
                XCTAssertEqual(engine.active.contains { $0.id == "gpu" }, elapsedAfterWake >= 120)
            }
        }
    }

    // 4e2ed11: retain only the most recent transitions still within the two-hour window.
    func testEventRetentionByAgeAndCount() {
        for interval in [0, 1, 600, 7_200, 7_201] {
            var engine = InsightEngine()
            var signals = Signals()
            var times: [Date] = []
            for tick in 0...32 {
                signals.now = Date(timeIntervalSince1970: Double(interval * tick))
                signals.online = tick.isMultiple(of: 2)
                engine.update(signals)
                if tick > 0 { times.insert(signals.now, at: 0) }
                let expected = times.filter { signals.now.timeIntervalSince($0) <= 7_200 }.prefix(12)
                XCTAssertEqual(engine.events.map(\.since), Array(expected))
                XCTAssertEqual(Set(engine.events.map(\.id)).count, expected.count)
            }
        }
    }

    // c962e84: helper attribution uses the outermost app for both CPU and memory totals.
    func testProcessGroupsConserveCPUAndSaturateMemory() throws {
        for app in ["Dia", "App With Spaces"] {
            for depth in 0...3 {
                let helpers = String(repeating: "/Frameworks/Nested.app", count: depth)
                let path = "/Applications/\(app).app/Contents\(helpers)/MacOS/main"
                for rss: UInt64 in [0, 1, UInt64.max / 1024, UInt64.max] {
                    let rows = "1 10.5 \(rss) Main\n2 1.5 \(rss) Helper"
                    let groups = ProcessReader.parse(rows) { _ in path }
                    let group = try XCTUnwrap(groups.first)
                    XCTAssertEqual(groups.count, 1)
                    XCTAssertEqual(group.name, app)
                    XCTAssertEqual(group.cpu, 12)
                    XCTAssertEqual(group.count, 2)
                    XCTAssertEqual(group.memory, rss > UInt64.max / 2048 ? .max : rss * 2048)
                }
            }
        }
    }

    // b6e24fa: all byte displays use numeric zero, including invalid or rounded-away samples.
    func testZeroBytesUseNumericLabels() {
        XCTAssertEqual(Format.bytes(0), "0 KB")
        for value: Int64 in [.min, -1, 0] {
            XCTAssertEqual(Format.diskBytes(value), "0 KB")
        }
        for value: Double in [-.infinity, -1, -0.0, 0, 0.49, .nan, .infinity] {
            XCTAssertEqual(Format.transferred(value), "0 KB")
            XCTAssertEqual(Format.rate(value), "0 KB/s")
        }
    }
}

extension HistoricalRegressionProperties {
    // b6b224e: deliver only held alerts that remain active, once, when the mute expires.
    func testMuteExpiryDeliversSurvivingAlertsAtTheCooldownBoundary() {
        let start = Date(timeIntervalSince1970: 0)
        let alerts = (0..<3).map { index in
            Insight(id: "condition-\(index)", severity: .warning, symbol: "", title: "", detail: nil,
                    since: start, notifies: index != 2)
        }
        let eligible = alerts.filter(\.notifies)
        for initiallyDelivered in [false, true] {
            for elapsed in [1_799, 1_800, 1_801] {
                for mask in 0..<8 {
                    var schedule = StatMonitor.NotificationSchedule()
                    if initiallyDelivered {
                        XCTAssertEqual(schedule.due(fresh: alerts, active: alerts, mutedUntil: nil, at: start), eligible)
                    }
                    let end = start.addingTimeInterval(Double(elapsed))
                    XCTAssertTrue(schedule.due(fresh: alerts, active: alerts, mutedUntil: end,
                                               at: end.addingTimeInterval(-1)).isEmpty)
                    let active = alerts.enumerated().compactMap { mask & (1 << $0.offset) == 0 ? nil : $0.element }
                    let expected = initiallyDelivered && elapsed < 1_800 ? [] : active.filter(\.notifies)
                    let delivered = schedule.due(fresh: [], active: active, mutedUntil: end, at: end)
                    XCTAssertEqual(delivered, expected)
                    XCTAssertTrue(schedule.due(fresh: [], active: alerts, mutedUntil: nil,
                                               at: end.addingTimeInterval(1_801)).isEmpty)
                }
            }
        }
    }
}

extension HistoricalRegressionProperties {
    // 42c6f7d: diagnostic images preserve layout at different sizes and input depths.
    @MainActor
    func testSnapshotConversionPreservesDimensionsAndNormalizesColor() throws {
        for name in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let space = try XCTUnwrap(CGColorSpace(name: name))
            for depth in [8, 16] {
                for (width, height) in [(1, 1), (7, 3), (3, 7)] {
                    let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                        bitsPerComponent: depth, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    let source = try XCTUnwrap(bitmap.makeImage())
                    let converted = try XCTUnwrap(AppDelegate.sRGB8(source))
                    XCTAssertEqual(converted.width, width)
                    XCTAssertEqual(converted.height, height)
                    XCTAssertEqual(converted.bitsPerComponent, 8)
                    XCTAssertEqual(converted.colorSpace?.name as String?, CGColorSpace.sRGB as String)
                }
            }
        }
    }

    // 37c8c49: a nearly empty small card and a nearly empty large drive use
    // different absolute thresholds. Exercise both sides of each boundary.
    func testDiskAlertsAtCapacityBoundaries() {
        for total: Int64 in [64_000_000_000, 499_999_999_999, 500_000_000_000, 1_000_000_000_000] {
            for boundary in [total / 20, total / 10, 10_000_000_000, 50_000_000_000] {
                for free in (boundary - 1)...(boundary + 1) {
                    var engine = InsightEngine()
                    var signals = Signals()
                    signals.volumes = [VolumeInfo(id: "v", name: "Test", url: URL(filePath: "/"),
                                                  total: total, available: free, isInternal: false)]
                    engine.update(signals)
                    let large = total >= 500_000_000_000
                    let critical = free * 20 < total || (large && free < 10_000_000_000)
                    let warning = free * 10 < total || (large && free < 50_000_000_000)
                    // Cards and sticks under 500 GB are meant to fill up: a note at most.
                    let expected: Insight.Severity? = !warning && !critical ? nil : !large ? .info : critical ? .critical : .warning
                    XCTAssertEqual(engine.active.first?.severity, expected)
                }
            }
        }
    }
}
