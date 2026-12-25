import AppKit
import SwiftUI
import XCTest
@testable import StatBar

/// The live controls as VoiceOver reads them, in a window far off screen.
@MainActor
final class PopoverAccessibilityTests: XCTestCase {
    private struct Node {
        let object: AnyObject
        var role: String { (object.accessibilityRole?() ?? nil)?.rawValue ?? "" }
        var label: String { (object.accessibilityLabel?() ?? nil) ?? "" }
        var value: String {
            let selector = NSSelectorFromString("accessibilityValue")
            guard object.responds(to: selector) else { return "" }
            return object.perform(selector)?.takeUnretainedValue() as? String ?? ""
        }
        func press() -> Bool { object.accessibilityPerformPress?() ?? false }
    }

    /// SwiftUI builds its tree only once an assistive app asks for it.
    private static let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    private func nodes(in root: AnyObject) -> [Node] {
        let children = (root.accessibilityChildren?() ?? nil) ?? []
        return [Node(object: root)] + children.flatMap { nodes(in: $0 as AnyObject) }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

    private func host(_ view: some View, size: CGSize) async throws -> NSView {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        NSApp.accessibilitySetValue(true, forAttribute: Self.enhanced)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            NSApp.accessibilitySetValue(false, forAttribute: Self.enhanced)
        }
        try await settle()
        return host
    }

    func testControlsAreNamedAndSectionsOpen() async throws {
        let name = "StatBarTests.Accessibility.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = StatMonitor()
        monitor.loadSnapshotFixture(.typical, alertCount: 1)
        let view = StatBarView(monitor: monitor, launchAtLogin: LaunchAtLoginController(managesService: false))
        let popover = try await host(view.defaultAppStorage(defaults), size: StatBarView.size)

        let controls = nodes(in: popover).filter { ["AXButton", "AXMenuButton", "AXRadioButton"].contains($0.role) }
        for label in ["Storage Settings", "Activity Monitor", "Settings", "Cores"] {
            XCTAssertTrue(controls.contains { $0.label == label }, "\(label) in \(controls.map(\.label))")
        }
        for title in ["Cores and heat", "Memory", "Power", "Network"] {
            func section() -> Node? {
                nodes(in: popover).first { $0.role == "AXButton" && $0.label.hasPrefix(title) && !$0.value.isEmpty }
            }
            XCTAssertEqual(section()?.value, "Collapsed", title)
            let count = nodes(in: popover).count
            XCTAssertEqual(section()?.press(), true, title)
            try await settle()
            XCTAssertEqual(section()?.value, "Expanded", title)
            XCTAssertGreaterThan(nodes(in: popover).count, count, "\(title) shows its details")
        }
    }

    func testOnlyARunningAppIsAButton() async throws {
        let finder = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let usage = ProcessUsage(name: "Finder", cpu: 60, memory: 1 << 30, count: 1)
        let size = CGSize(width: 320, height: 40)
        let running = try await host(ProcessRow(process: usage, value: "0.6", spokenValue: "0.6 cores", app: finder), size: size)
        XCTAssertEqual(nodes(in: running).first { $0.role == "AXButton" }?.label, "Finder, 0.6 cores")
        let background = try await host(ProcessRow(process: usage, value: "0.6", spokenValue: "0.6 cores", app: nil), size: size)
        XCTAssertFalse(nodes(in: background).contains { $0.role == "AXButton" })
        XCTAssertTrue(nodes(in: background).contains { $0.value == "Finder, 0.6 cores" })
    }
}
