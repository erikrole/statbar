import AppKit
import SwiftUI

/// Regular apps that are running, by the name Top apps shows for them. Rows are grouped by
/// app name, so actions are offered only when the name resolves here; never a raw signal.
@MainActor
enum RunningApps {
    static func byName() -> [String: NSRunningApplication] {
        var apps: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            for name in [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap({ $0 }) {
                apps[name] = app
            }
        }
        return apps
    }

    /// Asks first: the row sits one slip away from Quit, and unsaved work can't come back.
    static func confirmForceQuit(_ app: NSRunningApplication, name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force quit \(name)?"
        alert.informativeText = "Unsaved changes will be lost."
        // The first button is the default, so Return cancels.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Force Quit").hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { app.forceTerminate() }
    }
}

/// One line of Top apps. Clicking brings a regular app forward; right-click has the rest.
struct ProcessRow: View {
    let process: ProcessUsage
    let value: String
    let spokenValue: String
    let app: NSRunningApplication?

    var body: some View {
        HoverRow(isEnabled: app != nil) {
            app?.activate()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(process.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if process.count > 1 {
                    Text("×\(process.count)")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 8)
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(process.name), \(spokenValue)")
        .accessibilityHint(app == nil ? "" : "Shows the app")
        .help(app == nil ? process.name : "Show \(process.name)")
        .contextMenu {
            if let app {
                Button("Show \(process.name)") { app.activate() }
                Divider()
                Button("Quit \(process.name)") { app.terminate() }
                Button("Force Quit \(process.name)…") {
                    // Let the menu and popover finish closing before the dialog runs.
                    Task { @MainActor in RunningApps.confirmForceQuit(app, name: process.name) }
                }
                Divider()
            }
            Button("Open Activity Monitor") { NSWorkspace.shared.open(Insight.Action.activityMonitor.url) }
        }
    }
}
