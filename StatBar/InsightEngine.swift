import Foundation

/// Something worth your attention right now, or something that just happened.
struct Insight: Identifiable, Equatable, Sendable {
    enum Severity: Int, Comparable, Sendable {
        case info = 0, warning = 1, critical = 2
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Stable per condition ("runaway|Grok Bot"), so a condition is tracked, not re-announced.
    let id: String
    let severity: Severity
    let symbol: String
    let title: String
    let detail: String?
    let since: Date
    /// Whether this is worth a notification, not just a line in the popup.
    let notifies: Bool
    /// Where clicking the row takes you, if anywhere.
    var action: Action? = nil
    /// The app behind the condition, so the row can offer to show it.
    var culprit: String? = nil

    enum Action: Equatable, Sendable {
        case activityMonitor, storageSettings, batterySettings, networkSettings
        case openVolume(URL)

        var url: URL {
            switch self {
            case .activityMonitor: URL(filePath: "/System/Applications/Utilities/Activity Monitor.app")
            case .storageSettings: URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!
            case .batterySettings: URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!
            case .networkSettings: URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!
            case let .openVolume(url): url
            }
        }

        /// The button beside an alert.
        var buttonTitle: String {
            switch self {
            case .activityMonitor: "Activity Monitor"
            case .storageSettings: "Storage Settings"
            case .batterySettings: "Battery Settings"
            case .networkSettings: "Network Settings"
            case .openVolume: "Open"
            }
        }

        var title: String {
            switch self {
            case .activityMonitor: "Open Activity Monitor"
            case .storageSettings: "Open Storage Settings"
            case .batterySettings: "Open Battery Settings"
            case .networkSettings: "Open Network Settings"
            case .openVolume: "Open in Finder"
            }
        }
    }
}

/// One tick's worth of readings, gathered by `StatMonitor`.
struct Signals: Sendable {
    var now = Date()
    var cpu: Double = 0
    var gpu: Double?
    var memory: MemorySnapshot?
    var thermal: ProcessInfo.ThermalState = .nominal
    var battery: BatterySnapshot?
    var online: Bool?
    var transport: TransportKind = .none
    var interfaceName: String?
    var vpnConnected: Bool?
    /// nil when the slower readings weren't refreshed this tick.
    var processes: [ProcessUsage]?
    var volumes: [VolumeInfo]?
    var sleepBlockers: [SleepBlocker]?
}

/// Turns readings into a short, calm list of what matters. Conditions must hold for a
/// while before they show (no flicker from one busy second), and events such as a drive
/// mounting or the network dropping are logged once as they happen.
struct InsightEngine {
    struct Thresholds {
        var runawayCores = 1.5          // an app using more than 1.5 cores...
        var runawayAfter: TimeInterval = 60   // ...for a minute
        var gpuBusy = 0.9
        var gpuBusyAfter: TimeInterval = 120
        var heatCulpritCores = 2.0      // below this no single app explains the heat
        var offlineAfter: TimeInterval = 20   // Wi-Fi takes a while to return after wake
        var lowBattery = 20
        var criticalBattery = 10
        var lowDiskFraction = 0.1
        var lowDiskBytes: Int64 = 50_000_000_000
        /// A drive already listed stays until it is clearly past the line.
        var lowDiskExitFraction = 0.12
        var lowDiskExitBytes: Int64 = 60_000_000_000
        var largeVolumeBytes: Int64 = 500_000_000_000
        var swapGrowthBytes: UInt64 = 2_000_000_000
        var swapWindow: TimeInterval = 600
        var longSleepBlock: TimeInterval = 30 * 60
        var chargerDeficitAfter: TimeInterval = 180
        var chargerDeficitPercent = 2
        /// A Mac holding its charge can drift down a few points before topping up again.
        var chargerDriftPercent = 8
    }

    var thresholds = Thresholds()
    private(set) var active: [Insight] = []
    private(set) var events: [Insight] = []

    // Memory between ticks.
    private var firstSeen: [String: Date] = [:]
    private var lastProcesses: [ProcessUsage] = []
    private var lastVolumes: [VolumeInfo]?
    private var lastBlockers: [SleepBlocker] = []
    private var lastOnline: Bool?
    private var lastInterface: String?
    private var lastVPN: Bool?
    private var swapSamples: [(Date, UInt64)] = []
    private var blockerSince: [String: Date] = [:]
    /// When the battery started draining on AC, and its level then.
    private var drain: (since: Date, percent: Int, isHeavy: Bool)?
    private var eventCounter = 0

    static let maxEvents = 12
    /// "Recent" is about what just happened; a drive mounted this morning isn't news.
    static let eventLifetime: TimeInterval = 2 * 60 * 60

    /// Folds in one tick and returns the insights that just became active (for notifications).
    @discardableResult
    mutating func update(_ signals: Signals) -> [Insight] {
        let now = signals.now
        if let processes = signals.processes { lastProcesses = processes }
        if let blockers = signals.sleepBlockers { trackBlockers(blockers, now: now) }
        logEvents(signals, now: now)
        events.removeAll { now.timeIntervalSince($0.since) > Self.eventLifetime }

        var conditions: [Insight] = []
        conditions += runawayApps(now: now)
        conditions += memoryConditions(signals, now: now)
        conditions += heatConditions(signals, now: now)
        conditions += batteryConditions(signals, now: now)
        conditions += diskConditions(signals, now: now)
        conditions += networkConditions(signals, now: now)
        conditions += gpuConditions(signals, now: now)
        conditions += blockerConditions(now: now)

        let previous = Set(active.map(\.id))
        active = conditions.sorted { lhs, rhs in
            lhs.severity != rhs.severity ? lhs.severity > rhs.severity : lhs.since < rhs.since
        }
        return active.filter { !previous.contains($0.id) }
    }

    // MARK: - Sustained conditions

    /// Returns the start time once `condition` has held for `duration`, else nil.
    private mutating func sustained(_ key: String, _ condition: Bool, for duration: TimeInterval, now: Date) -> Date? {
        let pendingKey = "pending|\(key)"
        guard condition else {
            firstSeen[pendingKey] = nil
            return nil
        }
        let start = firstSeen[pendingKey] ?? now
        firstSeen[pendingKey] = start
        return now.timeIntervalSince(start) >= duration ? start : nil
    }

    private mutating func runawayApps(now: Date) -> [Insight] {
        var insights: [Insight] = []
        let hot = Set(lastProcesses.filter { $0.cpu >= thresholds.runawayCores * 100 && !Self.isSystemProcess($0.name) }.map(\.name))
        // Clear pending timers for apps that cooled off.
        for key in firstSeen.keys where key.hasPrefix("pending|runaway|") {
            let name = String(key.dropFirst("pending|runaway|".count))
            if !hot.contains(name) { firstSeen[key] = nil }
        }
        for process in lastProcesses where hot.contains(process.name) {
            guard let since = sustained("runaway|\(process.name)", true, for: thresholds.runawayAfter, now: now) else { continue }
            insights.append(Insight(
                id: "runaway|\(process.name)",
                severity: .info,
                symbol: "flame",
                title: "\(process.name) is busy",
                detail: "\(Format.cores(process.cpu)) cores for \(Format.duration(now.timeIntervalSince(since))).",
                since: since,
                notifies: false,
                action: .activityMonitor,
                culprit: process.name
            ))
        }
        return insights
    }

    private mutating func memoryConditions(_ signals: Signals, now: Date) -> [Insight] {
        guard let memory = signals.memory else { return [] }
        var insights: [Insight] = []
        let topMemory = lastProcesses.max { $0.memory < $1.memory }

        if memory.pressure != .normal,
           let since = sustained("memory", true, for: memory.pressure == .critical ? 0 : 20, now: now) {
            let culprit = topMemory.map { "\($0.name) is using the most (\(Format.bytes($0.memory)))." } ?? ""
            insights.append(Insight(
                id: "memory|\(memory.pressure.rawValue)",
                severity: memory.pressure == .critical ? .critical : .warning,
                symbol: "memorychip",
                title: memory.pressure == .critical ? "Memory is critically low" : "Memory is under pressure",
                detail: "\(culprit) Swap is \(Format.bytes(memory.swapUsed)).".trimmingCharacters(in: .whitespaces),
                since: since,
                notifies: memory.pressure == .critical,
                action: .activityMonitor,
                culprit: topMemory?.name
            ))
        } else if memory.pressure == .normal {
            _ = sustained("memory", false, for: 0, now: now)
        }

        swapSamples.append((now, memory.swapUsed))
        swapSamples.removeAll { now.timeIntervalSince($0.0) > thresholds.swapWindow }
        if let oldest = swapSamples.first, memory.swapUsed > oldest.1,
           memory.swapUsed - oldest.1 >= thresholds.swapGrowthBytes {
            insights.append(Insight(
                id: "swap",
                severity: .info,
                symbol: "arrow.up.right",
                title: "Swap grew \(Format.bytes(memory.swapUsed - oldest.1)) in \(Format.duration(now.timeIntervalSince(oldest.0)))",
                detail: topMemory.map { "\($0.name) is the largest app at \(Format.bytes($0.memory))." },
                since: oldest.0,
                notifies: false
            ))
        }
        return insights
    }

    private mutating func heatConditions(_ signals: Signals, now: Date) -> [Insight] {
        let hot = signals.thermal == .serious || signals.thermal == .critical
        guard let since = sustained("heat", hot || signals.thermal == .fair, for: hot ? 0 : 60, now: now) else { return [] }
        // Name an app only when it is big enough to be the reason.
        let culprit = lastProcesses.filter { $0.cpu >= thresholds.heatCulpritCores * 100 }.max { $0.cpu < $1.cpu }
        let gpuIsBusy = (signals.gpu ?? 0) >= thresholds.gpuBusy
        return [Insight(
            // One id for both hot levels, so serious → critical doesn't notify twice.
            id: hot ? "heat|hot" : "heat|warm",
            severity: hot ? .warning : .info,
            symbol: "thermometer.high",
            title: hot ? "Your Mac is hot" : "Your Mac is running warm",
            detail: culprit.map { "\($0.name) is using \(Format.cores($0.cpu)) cores." }
                ?? (gpuIsBusy ? "The GPU is fully busy." : nil),
            since: since,
            notifies: hot,
            action: .activityMonitor,
            culprit: culprit?.name
        )]
    }

    private mutating func batteryConditions(_ signals: Signals, now: Date) -> [Insight] {
        guard let battery = signals.battery else { return [] }
        var insights: [Insight] = []
        // Low counts on a charger too, unless it is really charging.
        // Hysteresis: enter at 20%, leave at 22%, so a battery hovering on the line
        // doesn't flicker in and out of the list.
        let wasLow = active.contains { $0.id.hasPrefix("battery|") }
        let isLow = wasLow ? battery.percent < thresholds.lowBattery + 2 : battery.percent <= thresholds.lowBattery
        if let since = sustained("battery", !battery.isCharging && !battery.isFull && isLow, for: 0, now: now) {
            let critical = battery.percent <= thresholds.criticalBattery
            insights.append(Insight(
                id: critical ? "battery|critical" : "battery|low",
                severity: critical ? .critical : .warning,
                symbol: critical ? "battery.0percent" : "battery.25percent",
                title: "Battery at \(battery.percent)%",
                detail: battery.remainingLabel.map { "\($0) at the current draw." },
                since: since,
                notifies: true,
                action: .batterySettings
            ))
        }
        // Plugged in but losing charge. macOS trades a few watts with the battery whenever it
        // holds a charge, so wait for a real fall in the level before blaming the charger.
        if !battery.isPluggedIn || battery.isCharging || battery.isFull || (battery.flowWatts ?? 0) > -2 {
            drain = nil
        } else if drain == nil || (battery.isDrainingOnAC && drain?.isHeavy == false
                                   // A showing alert keeps its totals when the drain gets worse.
                                   && !active.contains { $0.id == "charger" }) {
            drain = (now, battery.percent, battery.isDrainingOnAC)
        }
        if let drain, now.timeIntervalSince(drain.since) >= thresholds.chargerDeficitAfter,
           drain.percent - battery.percent >= (drain.isHeavy ? thresholds.chargerDeficitPercent : thresholds.chargerDriftPercent) {
            let charger = battery.adapterWatts.map { "the \($0) W charger" } ?? "the charger"
            insights.append(Insight(
                id: "charger",
                severity: .warning,
                symbol: "powerplug",
                title: "Battery is draining on the charger",
                detail: "Down \(drain.percent - battery.percent)% in \(Format.duration(now.timeIntervalSince(drain.since))) on \(charger).",
                since: drain.since,
                notifies: true,
                action: .batterySettings
            ))
        }
        return insights
    }

    private mutating func diskConditions(_ signals: Signals, now: Date) -> [Insight] {
        let volumes = signals.volumes ?? lastVolumes ?? []
        for key in firstSeen.keys where key.hasPrefix("pending|disk|") {
            let id = String(key.dropFirst("pending|disk|".count))
            if !volumes.contains(where: { $0.id == id }) { firstSeen[key] = nil }
        }
        return volumes.compactMap { volume in
            let isStartup = volume.id == "/"
            // A mounted disk image is always full. The sealed startup volume is read-only too.
            guard isStartup || !volume.isReadOnly else { return nil }
            // The absolute floor only applies to big drives; otherwise every camera card
            // or USB stick would count as "almost full" the moment it mounts.
            let fraction = Double(volume.available) / Double(max(volume.total, 1))
            let isLarge = volume.total >= thresholds.largeVolumeBytes
            let wasLow = active.contains { $0.id == "disk|\(volume.id)" }
            let lowFraction = wasLow ? thresholds.lowDiskExitFraction : thresholds.lowDiskFraction
            let lowBytes = wasLow ? thresholds.lowDiskExitBytes : thresholds.lowDiskBytes
            let low = fraction < lowFraction || (isLarge && volume.available < lowBytes)
            guard let since = sustained("disk|\(volume.id)", low, for: 0, now: now) else { return nil }
            let critical = fraction < thresholds.lowDiskFraction / 2 || (isLarge && volume.available < thresholds.lowDiskBytes / 5)
            // Cards and sticks are meant to fill up: worth a note, never an alarm.
            let isCard = !isStartup && !volume.isInternal && !isLarge
            return Insight(
                id: "disk|\(volume.id)",
                severity: isCard ? .info : critical ? .critical : .warning,
                symbol: isCard ? "externaldrive" : "externaldrive.badge.exclamationmark",
                title: "\(volume.name) is almost full",
                detail: "\(Format.volumeDetail(volume)).",
                since: since,
                notifies: !isCard,
                action: isStartup ? .storageSettings : .openVolume(volume.url)
            )
        }
    }

    private mutating func networkConditions(_ signals: Signals, now: Date) -> [Insight] {
        guard let since = sustained("offline", signals.online == false, for: thresholds.offlineAfter, now: now) else { return [] }
        return [Insight(
            id: "offline",
            severity: .critical,
            symbol: "wifi.exclamationmark",
            title: "You're offline",
            detail: signals.transport == .none ? "No network connection." : "macOS reports no working connection on \(signals.transport.rawValue).",
            since: since,
            notifies: true,
            action: .networkSettings
        )]
    }

    private mutating func gpuConditions(_ signals: Signals, now: Date) -> [Insight] {
        guard let since = sustained("gpu", (signals.gpu ?? 0) >= thresholds.gpuBusy, for: thresholds.gpuBusyAfter, now: now) else { return [] }
        return [Insight(
            id: "gpu",
            severity: .info,
            symbol: "square.stack.3d.up",
            title: "GPU fully busy",
            detail: "For \(Format.duration(now.timeIntervalSince(since))).",
            since: since,
            notifies: false
        )]
    }

    private mutating func trackBlockers(_ blockers: [SleepBlocker], now: Date) {
        lastBlockers = blockers
        let ids = Set(blockers.map(\.process))
        blockerSince = blockerSince.filter { ids.contains($0.key) }
        for blocker in blockers where blockerSince[blocker.process] == nil {
            blockerSince[blocker.process] = now
        }
    }

    private func blockerConditions(now: Date) -> [Insight] {
        blockerSince.compactMap { process, since in
            guard now.timeIntervalSince(since) >= thresholds.longSleepBlock else { return nil }
            return Insight(
                id: "awake|\(process)",
                severity: .info,
                symbol: "moon.zzz",
                title: "\(process) is keeping your Mac awake",
                detail: (["For \(Format.duration(now.timeIntervalSince(since)))"]
                    + [lastBlockers.first { $0.process == process }?.reason].compactMap { $0 }).joined(separator: " · "),
                since: since,
                notifies: false,
                action: .activityMonitor
            )
        }
    }

    // MARK: - Events

    private mutating func logEvents(_ signals: Signals, now: Date) {
        if let online = signals.online {
            if let lastOnline, lastOnline != online {
                log(online ? "Back online" : "Went offline", symbol: online ? "wifi" : "wifi.slash",
                    severity: online ? .info : .warning, now: now)
            }
            lastOnline = online
        }
        if let name = signals.interfaceName {
            if let lastInterface, lastInterface != name, signals.transport != .none {
                log("Switched to \(signals.transport.rawValue)", symbol: signals.transport.symbolName, severity: .info, now: now)
            }
            lastInterface = name
        }
        if let vpn = signals.vpnConnected {
            if let lastVPN, lastVPN != vpn {
                log(vpn ? "GlobalProtect connected" : "GlobalProtect disconnected", symbol: "lock.shield",
                    severity: .info, now: now)
            }
            lastVPN = vpn
        }
        if let volumes = signals.volumes {
            if let lastVolumes {
                let before = Set(lastVolumes.map(\.id))
                let after = Set(volumes.map(\.id))
                for volume in volumes where !before.contains(volume.id) {
                    log("\(volume.name) mounted", detail: "\(Format.capacity(volume.available)) free", symbol: "externaldrive.badge.plus",
                        severity: .info, now: now)
                }
                for volume in lastVolumes where !after.contains(volume.id) {
                    log("\(volume.name) ejected", symbol: "eject", severity: .info, now: now)
                }
            }
            lastVolumes = volumes
        }
    }

    /// Forgets half-elapsed timers, e.g. after the displays slept, so time asleep doesn't
    /// count toward "offline for 20 s" or "kept awake for 30 min".
    mutating func resetPending() {
        firstSeen = [:]
        blockerSince = [:]
        drain = nil
        swapSamples = []
        lastProcesses = []
        lastBlockers = []
    }

    private mutating func log(_ title: String, detail: String? = nil, symbol: String, severity: Insight.Severity, now: Date) {
        eventCounter &+= 1
        events.insert(Insight(id: "event|\(eventCounter)", severity: severity, symbol: symbol,
                              title: title, detail: detail, since: now, notifies: false), at: 0)
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
    }

    // MARK: - Classification

    static func isSystemProcess(_ name: String) -> Bool {
        ["kernel_task", "WindowServer", "launchd", ProcessReader.spotlight, ProcessReader.timeMachine].contains(name)
    }
}
