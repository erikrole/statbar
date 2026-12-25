import AppKit

/// Tells the displays going dark apart from the Mac itself sleeping. Only the second one
/// stops sampling: a render left running overnight still gets its alerts.
///
/// Selector observers run before the Mac finishes going to sleep, and in order. Two async
/// sequences could deliver sleep after wake and leave sampling paused for good.
@MainActor
final class SleepObserver: NSObject {
    private let center: NotificationCenter
    private let onDisplaySleep: () -> Void
    private let onSystemSleep: (Bool) -> Void

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         onDisplaySleep: @escaping () -> Void, onSystemSleep: @escaping (_ isAsleep: Bool) -> Void) {
        self.center = center
        self.onDisplaySleep = onDisplaySleep
        self.onSystemSleep = onSystemSleep
        super.init()
        center.addObserver(self, selector: #selector(displaysSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        // Lit displays mean someone is there, whatever else was or wasn't announced.
        center.addObserver(self, selector: #selector(woke), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    func stop() { center.removeObserver(self) }

    @objc private func displaysSlept() { onDisplaySleep() }
    @objc private func systemWillSleep() { onSystemSleep(true) }
    @objc private func woke() { onSystemSleep(false) }
}
