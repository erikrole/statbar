import Darwin
import XCTest
@testable import StatBar

final class AppLaunchTests: XCTestCase {
    func testDiagnosticModesAndDefaultsFlags() throws {
        XCTAssertEqual(try AppLaunchMode(arguments: []), .normal)
        XCTAssertEqual(try AppLaunchMode(arguments: ["--report"]), .report(seconds: 4.5))
        XCTAssertEqual(try AppLaunchMode(arguments: ["--report", "75"]), .report(seconds: 75))
        XCTAssertEqual(try AppLaunchMode(arguments: ["--report", "-notificationsEnabled", "NO"]), .report(seconds: 4.5))
        XCTAssertEqual(try AppLaunchMode(arguments: ["--snapshot", "/tmp/StatBar.png", "--snapshot-light"]), .snapshot(path: "/tmp/StatBar.png", light: true))
        XCTAssertEqual(try AppLaunchMode(arguments: ["--measure-idle"]), .measureIdle)
        XCTAssertFalse(AppLaunchMode.normal.isDiagnostic)
        XCTAssertTrue(AppLaunchMode.measureIdle.isDiagnostic)
        XCTAssertTrue(AppLaunchMode.report(seconds: 4.5).isDiagnostic)
        XCTAssertTrue(AppLaunchMode.snapshot(path: "/tmp/StatBar.png", light: false).isDiagnostic)
        XCTAssertTrue(AppLaunchMode.report(seconds: 4.5).isHeadless)
        XCTAssertTrue(AppLaunchMode.snapshot(path: "/tmp/StatBar.png", light: false).isHeadless)
        XCTAssertFalse(AppLaunchMode.normal.isHeadless)
        XCTAssertFalse(AppLaunchMode.measureIdle.isHeadless)
        XCTAssertEqual(try AppLaunchMode(arguments: ["--report", "86400"]), .report(seconds: 86_400))
    }

    func testInvalidDiagnosticsFailInsteadOfLaunchingAnOrdinaryCopy() {
        for arguments in [
            ["--report", "0"], ["--report", "-1"], ["--report", "nan"],
            ["--report", "inf"], ["--report", "later"], ["--report", "1e300"], ["--report", "86401"],
            ["--snapshot"], ["--snapshot", "--snapshot-light"],
            ["--measure-idle", "--report"], ["--report", "--snapshot", "/tmp/StatBar.png"],
        ] {
            XCTAssertThrowsError(try AppLaunchMode(arguments: arguments), "\(arguments)")
        }
    }

    func testConcurrentLaunchesElectExactlyOneCopyRegardlessOfEnumerationOrder() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        // PIDs can wrap; launch date takes precedence over numeric PID order.
        let oldest = AppInstance(processIdentifier: 900, launchDate: date)
        let middle = AppInstance(processIdentifier: 100, launchDate: date.addingTimeInterval(1))
        let newest = AppInstance(processIdentifier: 200, launchDate: date.addingTimeInterval(2))
        for instances in [[oldest, middle, newest], [newest, oldest, middle], [middle, newest, oldest]] {
            let survivors = instances.filter { candidate in !instances.contains { $0.precedes(candidate) } }
            XCTAssertEqual(survivors, [oldest])
        }
        XCTAssertFalse(oldest.precedes(oldest))
    }

    func testSameOrMissingLaunchDatesHaveDeterministicTieBreaks() {
        for date in [nil, Date(timeIntervalSince1970: 1_000)] {
            let first = AppInstance(processIdentifier: 10, launchDate: date)
            let second = AppInstance(processIdentifier: 11, launchDate: date)
            XCTAssertTrue(first.precedes(second))
            XCTAssertFalse(second.precedes(first))
        }
        let unknown = AppInstance(processIdentifier: 50, launchDate: nil)
        let known = AppInstance(processIdentifier: 10, launchDate: Date())
        XCTAssertTrue(unknown.precedes(known))
        XCTAssertFalse(known.precedes(unknown))
    }

    func testLaunchAtLoginAutoRegistrationRequiresInstalledApplicationsPath() {
        XCTAssertTrue(LaunchAtLoginPolicy.isInstalledInApplications(bundleURL: URL(filePath: "/Applications/StatBar.app")))
        XCTAssertFalse(LaunchAtLoginPolicy.isInstalledInApplications(bundleURL: URL(filePath: "/Users/role/Code/StatBar/build/run/Build/Products/Debug/StatBar.app")))
    }

    @MainActor
    func testClassicUpgradeAcknowledgesOnlyMatchingVersionWhileHelperHoldsLock() throws {
        try withClassicUpgradeFixture { app, backup, pending, ready, token, defaults in
            let lock = app.deletingLastPathComponent().appending(path: ".StatBar.app.updater-lock")
            let fd = open(lock.path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { return XCTFail("Could not open classic updater lock") }
            defer { close(fd) }
            XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)

            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.4", defaults: defaults)
            XCTAssertFalse(FileManager.default.fileExists(atPath: ready.path))

            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.5", defaults: defaults)
            XCTAssertEqual(try String(contentsOf: ready, encoding: .utf8), token)
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
        }
    }

    @MainActor
    func testClassicInstallOnQuitCleansUpOnNextLaunch() throws {
        try withClassicUpgradeFixture { app, backup, pending, ready, _, defaults in
            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.5", defaults: defaults)
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
            for artifact in [backup, pending, ready] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: artifact.path), artifact.lastPathComponent)
            }
        }
    }

    @MainActor
    func testClassicUpgradeFinishesCleanupAfterAnAcknowledgedRelaunchIsInterrupted() throws {
        try withClassicUpgradeFixture { app, backup, pending, ready, token, defaults in
            try Data(token.utf8).write(to: ready)
            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.5", defaults: defaults)
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
            for artifact in [backup, pending, ready] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: artifact.path), artifact.lastPathComponent)
            }
        }
    }

    @MainActor
    func testClassicUpgradePreservesBackupIfStartupRecordCannotBeRead() throws {
        try withClassicUpgradeFixture { app, backup, pending, ready, _, defaults in
            try Data("incomplete startup record".utf8).write(to: pending)
            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.5", defaults: defaults)
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: ready.path))
        }
    }

    @MainActor
    func testCleanSparkleLaunchLeavesNoClassicUpdaterLock() throws {
        try withClassicUpgradeFixture { app, backup, pending, _, _, defaults in
            let fm = FileManager.default
            try fm.removeItem(at: backup)
            try fm.removeItem(at: pending)
            AppUpdate.finishClassicUpgrade(at: app, version: "1.0.5", defaults: defaults)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["StatBar.app"])
        }
    }

    @MainActor
    private func withClassicUpgradeFixture(
        _ test: (URL, URL, URL, URL, String, UserDefaults) throws -> Void
    ) throws {
        let fm = FileManager.default
        let suite = "StatBarTests.ClassicUpgrade.\(UUID())"
        let root = fm.temporaryDirectory.appending(path: suite)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let app = root.appending(path: "StatBar.app")
        let backup = root.appending(path: ".StatBar.app.backup")
        let pending = root.appending(path: ".StatBar.app.updater-startup")
        let ready = root.appending(path: ".StatBar.app.updater-ready")
        for bundle in [app, backup] {
            try fm.createDirectory(at: bundle, withIntermediateDirectories: false)
        }
        let token = UUID().uuidString
        try JSONEncoder().encode(["token": token, "version": "1.0.5"]).write(to: pending)
        try test(app, backup, pending, ready, token, defaults)
    }
}
