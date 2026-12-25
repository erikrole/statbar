import SwiftUI
import XCTest
@testable import StatBar

final class VerdictTests: XCTestCase {
    private func text(_ attention: Insight.Severity? = nil, notes: Int = 0, thermal: ProcessInfo.ThermalState = .nominal,
                      cpu: Double = 0.1, gpu: Double? = 0.1, top: (String, Double)? = nil) -> String {
        Verdict.make(attention: attention, noteCount: notes, thermal: thermal, cpu: cpu, gpu: gpu, coreCount: 18,
                     processes: top.map { [ProcessUsage(name: $0.0, cpu: $0.1 * 100, memory: 0, count: 1)] } ?? []).text
    }

    func testPriority() {
        XCTAssertEqual(text(), "All quiet")
        XCTAssertEqual(text(.info, notes: 1), "1 note")
        XCTAssertEqual(text(.info, notes: 2), "2 notes")
        XCTAssertEqual(text(cpu: 0.8, top: ("Xcode", 12)), "Xcode is using 12 of 18 cores")
        XCTAssertEqual(text(thermal: .fair, cpu: 0.8, top: ("Xcode", 12)), "Warm · Xcode is using 12 of 18 cores")
        XCTAssertEqual(text(.warning, thermal: .serious, gpu: 0.95), "Needs attention · GPU is fully busy")
        XCTAssertEqual(text(.critical), "Critical")
    }

    func testAnAppIsNamedOnlyWhenItExplainsTheLoad() {
        XCTAssertEqual(text(cpu: 0.9, top: ("node", 2.5)), "Many apps are busy · 16 of 18 cores")
        XCTAssertEqual(text(cpu: 0.66, top: ("node", 1.2)), "Many apps are busy · 12 of 18 cores")
        XCTAssertEqual(text(cpu: 0.15, top: ("node", 1.9)), "All quiet")
        XCTAssertEqual(text(cpu: 1, top: ("Renderer", 30)), "Renderer is using 18 of 18 cores")
        XCTAssertEqual(text(cpu: .nan, gpu: .nan, top: ("x", .nan)), "All quiet")
    }

    func testShortNames() {
        XCTAssertEqual(Format.shortAppName("Adobe After Effects 2026 (Beta) Render Engine"), "After Effects Render Engine")
        XCTAssertEqual(Format.shortAppName("Adobe Premiere Pro 2026"), "Premiere Pro")
        XCTAssertEqual(Format.shortAppName("Adobe"), "Adobe")
        XCTAssertEqual(Format.shortAppName("2026"), "2026")
        XCTAssertEqual(Format.shortAppName("Xcode"), "Xcode")
    }

    func testCapacityText() {
        for (bytes, expected): (Int64, String) in [(0, "0 KB"), (-5, "0 KB"), (605_400_000_000, "605 GB"), (13_400_000_000, "13 GB"),
                                                   (8_240_000_000, "8.2 GB"), (2_400_000_000_000, "2.4 TB"), (999_600_000_000, "1 TB"),
                                                   (400_000_000, "400 MB")] {
            XCTAssertEqual(Format.capacity(bytes), expected)
        }
    }

    func testFreeNowIsMentionedOnlyWhenItIsLow() {
        func now(_ available: Int64, _ free: Int64?) -> String? {
            Format.volumeFreeNow(VolumeInfo(id: "/", name: "", url: URL(filePath: "/"), total: 2_000_000_000_000,
                                            available: available * 1_000_000_000, isInternal: true, freeNow: free.map { $0 * 1_000_000_000 }))
        }
        XCTAssertEqual(now(605, 13), "13 GB free now")
        XCTAssertNil(now(605, 148))
        XCTAssertNil(now(15, 13))
        XCTAssertNil(now(605, nil))
    }

    @MainActor
    func testAppNamesNeverResolveToTheWrongApp() {
        typealias App = (file: String, display: String)
        func resolve(_ apps: [App]) -> [String: String] {
            RunningApps.resolve(apps, fileName: { $0.file }, displayName: { $0.display }).mapValues(\.file)
        }
        let both: [App] = [("Xcode", "Xcode"), ("Xcode-beta", "Xcode")]
        XCTAssertEqual(resolve(both), ["Xcode": "Xcode", "Xcode-beta": "Xcode-beta"])
        XCTAssertEqual(resolve(both.reversed()), ["Xcode": "Xcode", "Xcode-beta": "Xcode-beta"])
        XCTAssertEqual(resolve([("StatBar", "Monitor")]), ["StatBar": "StatBar", "Monitor": "StatBar"])
        XCTAssertEqual(resolve([("Tool", "Tool"), ("Tool", "Tool")]), [:], "two copies: offer nothing")
    }

    func testFanSummary() {
        XCTAssertNil(Format.fanSummary(speeds: [], maximums: []))
        XCTAssertEqual(Format.fanSummary(speeds: [0, 0], maximums: [5_000, 5_000]), "Fans off")
        XCTAssertEqual(Format.fanSummary(speeds: [1_000, 3_000], maximums: [5_000, 5_000]), "Fans 60%")
        XCTAssertEqual(Format.fanSummary(speeds: [1_000, 3_000], maximums: []), "Fans 3000 rpm")
    }

    /// The point of the layout: an ordinary day, and a day with one problem, need no scrolling.
    @MainActor
    func testReadingsFitWithoutScrolling() throws {
        let name = "StatBarTests.Layout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = StatMonitor()
        let login = LaunchAtLoginController(managesService: false)
        func height<V: View>(_ view: V) -> CGFloat {
            NSHostingController(rootView: view.frame(width: StatBarView.size.width).defaultAppStorage(defaults))
                .sizeThatFits(in: CGSize(width: StatBarView.size.width, height: 10_000)).height
        }
        let view = StatBarView(monitor: monitor, launchAtLogin: login)
        monitor.loadSnapshotFixture(.typical)
        let footer = height(PopoverFooter(monitor: monitor, launchAtLogin: login))
        let quiet = height(view.cards)
        XCTAssertGreaterThan(quiet, 300, "the cards were laid out")
        XCTAssertLessThanOrEqual(quiet + footer + 1, StatBarView.size.height)
        monitor.loadSnapshotFixture(.typical, alertCount: 1)
        XCTAssertLessThanOrEqual(height(view.cards) + footer + 1, StatBarView.size.height + 34,
                                 "with one alert only the notes line may fall below the fold")
        print("LAYOUT quiet=\(quiet) alert=\(height(view.cards)) footer=\(footer)")
    }
}
