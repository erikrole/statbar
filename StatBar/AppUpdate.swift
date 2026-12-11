import AppKit
import AppUpdater
import AppUpdaterSparkle

@MainActor
enum AppUpdate {
    static var busyReason: @MainActor @Sendable () -> String? = { nil }
    /// A downloaded update installs when Monitor quits. The feed and public key come from Info.plist.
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
        let bundle = Bundle.main
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            finishClassicUpgrade(at: bundle.bundleURL, version: version, defaults: .standard)
        }
        updater.checkOnLaunch()
        #endif
    }

    /// Classic releases may upgrade directly to any later Sparkle build. Their
    /// helper waits for the startup receipt before discarding the previous app.
    static func finishClassicUpgrade(at appURL: URL, version: String, defaults: UserDefaults) {
        // An acknowledged record can still need cleanup if the helper exited
        // before removing the backup or receipts. Let AppUpdater handle both.
        let startupRecord = appURL.deletingLastPathComponent().appending(path: ".\(appURL.lastPathComponent).updater-startup")
        guard FileManager.default.fileExists(atPath: startupRecord.path) else { return }
        let classic = AppUpdater(.init(repository: "erikrole/StatBar", assetName: "StatBar.zip",
                                       appURL: appURL, currentVersion: version, postUpdate: .quiet),
                                 defaults: defaults)
        classic.markStartupReady()
    }

    static func checkNow() { updater.checkNow() }
}
