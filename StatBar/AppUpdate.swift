import AppKit
import AppUpdaterSparkle

/// One updater for the lifetime of the host.
@MainActor
enum AppUpdate {
    static var busyReason: @MainActor @Sendable () -> String? = { nil }
    /// Prototype: Sparkle underneath, the same pill on top. The feed and public key come from Info.plist.
    static let updater = SparkleUpdater(.init(
        busyReason: { busyReason() },
        autoInstall: { UserDefaults.standard.object(forKey: autoUpdateKey) as? Bool ?? true }
    ))

    /// The Settings switch; on unless turned off.
    nonisolated static let autoUpdateKey = "autoUpdate"
    nonisolated static let installOnQuitKey = "installUpdatesOnQuit"

    static var isPreparing: Bool { updater.isInstalling && !updater.isAwaitingRelaunch }

    static func checkOnLaunch() {
        #if !DEBUG
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }
        updater.checkOnLaunch()
        #endif
    }

    static func checkNow() { updater.checkNow() }
}
