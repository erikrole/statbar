import AppKit
import AppUpdaterSparkle

/// One updater for the lifetime of the host.
@MainActor
enum AppUpdate {
    static var busyReason: @MainActor @Sendable () -> String? = { nil }
    /// Prototype: Sparkle underneath. A downloaded update installs when Monitor quits; until then a dot marks the
    /// menu bar icon and a row (a card after three days) sits under the popover header. The feed and public key
    /// come from Info.plist.
    static let updater = SparkleUpdater(.init(
        busyReason: { busyReason() },
        autoInstall: { UserDefaults.standard.object(forKey: autoUpdateKey) as? Bool ?? true },
        presentation: .host,
        escalationDelay: escalationDelay
    ))

    /// Three days; `-UpdateEscalationSeconds <n>` shortens it for checking the card.
    private static var escalationDelay: TimeInterval {
        let override = UserDefaults.standard.double(forKey: "UpdateEscalationSeconds")
        return override > 0 ? override : 3 * 24 * 60 * 60
    }

    /// The Settings switch; on unless turned off.
    nonisolated static let autoUpdateKey = "autoUpdate"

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
