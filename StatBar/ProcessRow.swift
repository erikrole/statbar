import AppKit
import SwiftUI

/// Regular apps that are running, by the name Top apps shows for them. Rows are grouped by
/// app name, so actions are offered only when the name resolves here; never a raw signal.
@MainActor
enum RunningApps {
    static func byName() -> [String: NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        return resolve(apps, fileName: { $0.bundleURL?.deletingPathExtension().lastPathComponent },
                       displayName: \.localizedName)
    }

    /// Rows are named after the app's file, so file names win: Xcode-beta also calls itself
    /// "Xcode". A name two apps share resolves to neither, since quitting the wrong one loses work.
    static func resolve<App>(_ apps: [App], fileName: (App) -> String?, displayName: (App) -> String?) -> [String: App] {
        func unique(_ name: (App) -> String?) -> [String: App] {
            Dictionary(grouping: apps.filter { name($0) != nil }, by: { name($0) ?? "" })
                .compactMapValues { $0.count == 1 ? $0[0] : nil }
        }
        let fileNames = Set(apps.compactMap(fileName))
        return unique(fileName).merging(unique(displayName).filter { !fileNames.contains($0.key) }) { file, _ in file }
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
                    // Not a Task: a modal dialog inside one would hold the main queue, and
                    // sampling with it, until it closed.
                    let name = process.name
                    RunLoop.main.perform {
                        MainActor.assumeIsolated { RunningApps.confirmForceQuit(app, name: name) }
                    }
                }
                Divider()
            }
            Button("Open Activity Monitor") { NSWorkspace.shared.open(Insight.Action.activityMonitor.url) }
        }
    }
}
