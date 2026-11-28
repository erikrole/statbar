import AppKit
import SwiftUI

struct StatBarView: View {
    /// The popover's fixed size, shared with the app delegate.
    static let size = CGSize(width: 360, height: 600)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var monitor: StatMonitor
    @Bindable var launchAtLogin: LaunchAtLoginController
    @AppStorage("processSort") private var processSort: ProcessSort = .cpu
    @AppStorage("showCoreDetails") private var showCoreDetails = false
    @AppStorage("showMemoryDetails") private var showMemoryDetails = false
    @AppStorage(AppUpdate.autoUpdateKey) private var autoUpdate = true
    @AppStorage(AppUpdate.installOnQuitKey) private var installOnQuit = false
    @AppStorage("showPowerDetails") private var showPowerDetails = false
    @AppStorage("showNetworkDetails") private var showNetworkDetails = false
    @AppStorage("showHistory") private var showHistory = false
    @AppStorage("showRecentEvents") private var showRecentEvents = false
    @AppStorage("showAllVolumes") private var showAllVolumes = false
    /// Set by `--snapshot`, which can't draw AppKit controls such as the segmented picker.
    var isSnapshot = false

    enum ProcessSort: String, CaseIterable, Identifiable {
        // Raw values are stored preferences; keep them stable.
        case cpu = "CPU"
        case memory = "Memory"
        var id: Self { self }
        var label: String { self == .cpu ? "Cores" : "Memory" }
    }

    /// Volumes listed before the rest fold into a disclosure.
    private static let visibleVolumes = 4

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                cards
            }
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: - Cards

    /// Every section, without the scroll view, so `--snapshot` can render it too.
    var cards: some View {
        VStack(spacing: 0) {
            FamilyHeader(title: "Monitor",
                         subtitle: headerStatus.text,
                         statusSymbol: headerStatus.symbol,
                         statusColor: headerStatus.color)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            if !monitor.insights.isEmpty || !monitor.recentEvents.isEmpty {
                nowCard.transition(.opacity)
            }
            // What you open the popover for comes first: load, then the apps behind it.
            VStack(spacing: 0) {
                computeCard
                processesCard
                memoryCard
                powerCard
                networkCard
                disksCard
                historyCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: monitor.insights.map(\.id))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: monitor.recentEvents.isEmpty)
    }

    /// Info-only notes don't claim the Mac needs attention; the menu bar stays quiet for them too.
    private var headerStatus: (text: String, symbol: String, color: Color) {
        switch monitor.attentionLevel {
        case nil:
            ("All quiet", "checkmark.circle", .secondary)
        case .info?:
            (monitor.insights.count == 1 ? "1 note" : "\(monitor.insights.count) notes", "info.circle", .secondary)
        case .warning?:
            ("Needs attention", "exclamationmark.circle", Tone.warning.fill)
        case .critical?:
            ("Critical", "exclamationmark.octagon", Tone.critical.fill)
        }
    }

    /// What needs attention right now, most serious first, plus what just happened.
    private var nowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(monitor.insights) { insight in
                InsightRow(insight: insight)
                    .transition(.opacity)
            }
            if !monitor.recentEvents.isEmpty {
                DisclosureGroup(isExpanded: $showRecentEvents) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(monitor.recentEvents) { event in
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: event.symbol)
                                    .foregroundStyle(Tone(event.severity).fill)
                                    .frame(width: 16)
                                    .accessibilityHidden(true)
                                Text(event.title)
                                    .foregroundStyle(.primary)
                                if let detail = event.detail { Text("· \(detail)") }
                                Spacer(minLength: 8)
                                Text(event.since.formatted(date: .omitted, time: .shortened))
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                            .lineLimit(1)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Recent · \(monitor.recentEvents.count)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(nowBackground)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: monitor.attentionLevel)
    }

    /// A wash only when something needs a look. A quiet Mac stays on the popover's own paper.
    private var nowBackground: Color {
        switch monitor.attentionLevel {
        case .critical: Tone.critical.fill.opacity(0.10)
        case .warning: Tone.warning.fill.opacity(0.12)
        default: Color.clear
        }
    }

    private var computeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    computeMetric("CPU", value: Format.percent(monitor.cpu), history: monitor.cpuHistory, tint: Palette.cpu)
                    Divider()
                    computeMetric("GPU", value: monitor.gpu.map(Format.percent) ?? "–", history: monitor.gpuHistory, tint: Palette.gpu)
                }
                .fixedSize(horizontal: false, vertical: true)
                if !monitor.coreGroups.isEmpty {
                    Details(isExpanded: $showCoreDetails, label: "CPU cores") {
                        ForEach(monitor.coreGroups) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text("\(group.name) · \(group.coreCount) cores")
                                    Spacer(minLength: 8)
                                    Text(Format.percent(group.load)).monospacedDigit()
                                }
                                CoreBars(loads: group.coreLoads)
                            }
                        }
                    }
                }
                heatLine
            }
            .padding(.vertical, 12)
        }
    }

    /// Heat is usually "Cool", so it rides along with the load it comes from
    /// instead of taking a section of its own.
    private var heatLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "thermometer.medium")
                .accessibilityHidden(true)
            Text("Heat")
            Text(monitor.thermalLabel)
                .fontWeight(.medium)
                .foregroundStyle(thermalTone.text)
                .fixedSize()
                .layoutPriority(1)
            Spacer(minLength: 8)
            // The thermal state always wins the width; fans shorten, then step aside.
            ViewThatFits(in: .horizontal) {
                fanReadings(compact: false)
                fanReadings(compact: true)
                EmptyView()
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func fanReadings(compact: Bool) -> some View {
        if monitor.fanSpeeds.isEmpty {
            Text(monitor.hasReadFans ? "No fan readings" : "Reading fans…")
                .fixedSize()
        } else if compact {
            Text("Fans " + monitor.fanSpeeds.map { Format.rpm($0) }.joined(separator: " · "))
                .fixedSize()
        } else {
            HStack(spacing: 8) {
                // Fixed columns, so "Off" becoming "1858 rpm" doesn't push its neighbour.
                ForEach(Array(monitor.fanSpeeds.enumerated()), id: \.offset) { index, rpm in
                    Text(Format.fanReading(rpm, index: index, count: monitor.fanSpeeds.count))
                        .frame(minWidth: 84, alignment: .trailing)
                        .fixedSize()
                }
            }
        }
    }

    private func computeMetric(_ title: String, value: String, history: [Double], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 4)
                Text(value).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            Sparkline(values: history, tint: tint, height: 28)
                .overlay {
                    if value == "–" {
                        Text("Unavailable")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value == "–" ? "unavailable" : value)")
    }

    private var processesCard: some View {
        VStack(spacing: 0) {
            Divider()
            Card(title: "Top apps", value: nil) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(topProcesses) { process in
                        processRow(process)
                    }
                }
                .font(.caption)
                if monitor.processes.isEmpty {
                    Text("Reading…").font(.caption).foregroundStyle(.secondary)
                }
            } accessory: {
                if !isSnapshot {
                    Picker("Sort", selection: $processSort) {
                        ForEach(ProcessSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()
                    .help("Sort by CPU cores or memory")
                }
            }
        }
    }

    private func processRow(_ process: ProcessUsage) -> some View {
        let value = processSort == .cpu ? Format.processCores(process.cpu) : Format.bytes(process.memory)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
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
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(process.name), \(processSort == .cpu ? "\(value) cores" : value)")
        .contextMenu { ProcessMenu(name: process.name) }
    }

    private var topProcesses: [ProcessUsage] {
        let sorted = processSort == .cpu
            ? monitor.processes.sorted { $0.cpu > $1.cpu }
            : monitor.processes.sorted { $0.memory > $1.memory }
        return Array(sorted.prefix(6))
    }

    @ViewBuilder
    private var memoryCard: some View {
        if let memory = monitor.memory {
            let tone = Tone(memory.pressure)
            VStack(spacing: 0) {
                Divider()
                Card(title: "Memory", value: memory.pressure.label, tone: tone) {
                    UsageBar(fraction: memory.usedFraction, tint: tone.fill)
                    Details(isExpanded: $showMemoryDetails, label: "\(Format.gigabytes(memory.used)) of \(Format.gigabytes(memory.total)) used") {
                        Sparkline(values: monitor.memoryHistory, tint: tone.fill, height: 28)
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                            StatRow("Compressed", Format.bytes(memory.compressed))
                            StatRow("Cached files", Format.bytes(memory.cached))
                            StatRow("Swap", memory.swapTotal == 0 ? "None" : "\(Format.bytes(memory.swapUsed)) of \(Format.bytes(memory.swapTotal))")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var powerCard: some View {
        if let battery = monitor.battery {
            let tone = batteryTone(battery)
            VStack(spacing: 0) {
                Divider()
                Card(
                    title: "Power",
                    value: "\(battery.percent)%",
                    tone: tone,
                    symbol: batterySymbol(battery)
                ) {
                    UsageBar(fraction: Double(battery.percent) / 100, tint: tone.fill)
                    Details(isExpanded: $showPowerDetails, label: [battery.stateLabel, battery.remainingLabel].compactMap { $0 }.joined(separator: " · ")) {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                            if let flow = battery.flowWatts, flow.isFinite, abs(flow) >= 0.1 {
                                StatRow(flow > 0 ? "Into battery" : "Drawing", Format.watts(flow))
                            }
                            if let adapter = battery.adapterWatts {
                                StatRow("Charger", "\(adapter) W")
                            }
                            if let health = battery.health {
                                StatRow("Health", "\(Format.percent(health))\(battery.cycleCount.map { " · \($0) cycles" } ?? "")")
                            }
                        }
                        if !monitor.sleepBlockers.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Keeping your Mac awake")
                                    .font(.caption.weight(.medium))
                                sleepBlockerList
                            }
                        }
                    }
                }
            }
        } else if !monitor.sleepBlockers.isEmpty {
            // Desktops have no battery, but what keeps them awake still matters.
            VStack(spacing: 0) {
                Divider()
                Card(title: "Keeping your Mac awake", value: "\(monitor.sleepBlockers.count)", symbol: "moon.zzz") {
                    sleepBlockerList
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sleepBlockerList: some View {
        ForEach(monitor.sleepBlockers) { blocker in
            let scope = blocker.preventsDisplaySleep ? "Display" : "System"
            Text("\(scope) · \(blocker.process): \(blocker.reason)")
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(blocker.reason)
        }
    }

    private var networkCard: some View {
        let network = monitor.network
        let status: (String, Tone) = switch monitor.internetReachable {
        case .some(true): ("Online", .healthy)
        case .some(false): ("Offline", .critical)
        case .none: ("Checking", .neutral)
        }
        // One shared scale with a floor, so background chatter stays near the baseline
        // and down and up can be compared at a glance.
        let peakDown = monitor.downloadHistory.max() ?? 0
        let peakUp = monitor.uploadHistory.max() ?? 0
        let scale = max(peakDown, peakUp, 100_000)
        return VStack(spacing: 0) {
            Divider()
            Card(title: "Network", value: status.0, tone: status.1, symbol: network.transport.symbolName) {
                HStack(spacing: 12) {
                    RateGraph(label: "Download", rate: monitor.downloadRate, values: monitor.downloadHistory, scale: scale, tint: Palette.download, symbol: "arrow.down")
                    RateGraph(label: "Upload", rate: monitor.uploadRate, values: monitor.uploadHistory, scale: scale, tint: Palette.upload, symbol: "arrow.up")
                }
                if network.interfaceName == nil {
                    Text("No network connection")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Details(isExpanded: $showNetworkDetails, label: network.displayName ?? network.transport.rawValue) {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                            if let speed = network.linkSpeedBitsPerSecond { StatRow("Link speed", Format.linkSpeed(speed)) }
                            if let address = network.localAddress { StatRow("IP address", address) }
                            if let router = network.routerAddress { StatRow("Router", router) }
                            if SystemNetworkReader.isGlobalProtectInstalled {
                                let vpnStatus = monitor.vpnStatusKnown
                                    ? (network.vpnTunnel == nil ? "GlobalProtect off" : "GlobalProtect connected")
                                    : "Checking GlobalProtect"
                                StatRow("VPN", vpnStatus)
                            }
                            StatRow("Peak, 2 min", "↓ \(Format.rate(peakDown)) · ↑ \(Format.rate(peakUp))")
                            if let since = monitor.connectedSince {
                                StatRow("Since \(since.formatted(date: .omitted, time: .shortened))",
                                        "↓ \(Format.transferred(monitor.sessionDownloadBytes)) · ↑ \(Format.transferred(monitor.sessionUploadBytes))")
                            }
                        }
                    }
                }
            }
        }
    }

    private var disksCard: some View {
        let shown = Array(monitor.volumes.prefix(Self.visibleVolumes))
        let more = Array(monitor.volumes.dropFirst(Self.visibleVolumes))
        return VStack(spacing: 0) {
            Divider()
            Card(title: "Disks", value: nil) {
                ForEach(shown) { volume in
                    volumeRow(volume)
                }
                if !more.isEmpty {
                    Details(isExpanded: $showAllVolumes, label: "\(more.count) more") {
                        ForEach(more) { volume in
                            volumeRow(volume)
                        }
                    }
                }
            } accessory: {
                // Words, not arrows: the network card already uses arrows for down/up.
                HStack(spacing: 8) {
                    Text("Read \(Format.rate(monitor.readRate))")
                        .frame(minWidth: 88, alignment: .trailing)
                    Text("Write \(Format.rate(monitor.writeRate))")
                        .frame(minWidth: 96, alignment: .trailing)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Daily CPU and network totals from the hourly history Monitor keeps for 30 days.
    private var historyCard: some View {
        VStack(spacing: 0) {
            Divider()
            Details(isExpanded: $showHistory, label: "Past 7 days") {
                if monitor.historyDays.isEmpty {
                    Text("Monitor keeps an hourly summary; the first days appear here as they finish.")
                } else {
                    DailyBars(days: monitor.historyDays)
                        .frame(height: 64)
                        .accessibilityElement()
                        .accessibilityLabel(historyAccessibility)
                    HStack(spacing: 16) {
                        Label(Format.diskBytes(Int64(monitor.historyDays.reduce(0) { $0 + $1.downloadBytes })), systemImage: "arrow.down")
                        Label(Format.diskBytes(Int64(monitor.historyDays.reduce(0) { $0 + $1.uploadBytes })), systemImage: "arrow.up")
                        Spacer()
                        Text("CPU average · peak").foregroundStyle(.tertiary)
                    }
                    .monospacedDigit()
                    .symbolRenderingMode(.monochrome)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private var historyAccessibility: String {
        monitor.historyDays.map {
            "\($0.day.formatted(.dateTime.weekday(.wide))): CPU average \(Format.percent($0.cpuAverage)), peak \(Format.percent($0.cpuMax))"
        }.joined(separator: "; ")
    }

    private func volumeRow(_ volume: VolumeInfo) -> some View {
        // Same verdict as the alert list, which judges the kernel's free-space figure.
        let tone = monitor.insights.first { $0.id == "disk|\(volume.id)" }.map { Tone($0.severity) }
        let free = "\(Format.diskBytes(volume.available)) free"
        return Button {
            NSWorkspace.shared.open(volume.url)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                        .foregroundStyle(.secondary)
                    Text(volume.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(free)
                        .monospacedDigit()
                        .foregroundStyle(tone?.text ?? .secondary)
                        .fixedSize()
                        .layoutPriority(1)
                }
                .font(.caption)
                UsageBar(fraction: volume.usedFraction, tint: tone?.fill ?? Palette.disk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(volume.name)")
        .accessibilityLabel("\(volume.name), \(free), \(Format.percent(volume.usedFraction)) used")
        .accessibilityHint("Opens in Finder")
        .contextMenu {
            Button("Open in Finder") { NSWorkspace.shared.open(volume.url) }
            if !volume.isInternal {
                Button("Eject \(volume.name)") { Self.eject(volume.url) }
            }
        }
    }

    /// Unmounting can take a while (a drive finishing writes), so it runs asynchronously.
    private static func eject(_ url: URL) {
        FileManager.default.unmountVolume(at: url, options: [.allPartitionsAndEjectDisk]) { error in
            guard error != nil else { return }
            Task { @MainActor in NSSound.beep() }
        }
    }

    private var footer: some View {
        HStack {
            Button("Activity Monitor") {
                NSWorkspace.shared.open(Insight.Action.activityMonitor.url)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            Spacer()
            Menu {
                Toggle("Alerts", isOn: $monitor.notificationsEnabled)
                Menu("Alert When") {
                    Picker("An app uses", selection: $monitor.alertPreferences.appCores) {
                        Text("Off").tag(0.0)
                        ForEach(AlertPreferences.appCoreChoices, id: \.self) { Text("More than \(Int($0)) core\($0 == 1 ? "" : "s")").tag($0) }
                    }
                    Picker("CPU stays above", selection: $monitor.alertPreferences.cpuPercent) {
                        Text("Off").tag(0)
                        ForEach(AlertPreferences.cpuChoices, id: \.self) { Text("\($0)%").tag($0) }
                    }
                    Picker("Uploads stay above", selection: $monitor.alertPreferences.uploadMegabytesPerSecond) {
                        Text("Off").tag(0)
                        ForEach(AlertPreferences.uploadChoices, id: \.self) { Text("\($0) MB/s").tag($0) }
                    }
                    Text("Each must last five minutes.")
                }
                if monitor.notificationsEnabled {
                    if monitor.alertsAreMuted, let until = monitor.alertsMutedUntil {
                        Button("Unmute Alerts (muted until \(until.formatted(date: .omitted, time: .shortened)))") {
                            monitor.alertsMutedUntil = nil
                        }
                    } else {
                        Button("Mute Alerts for 1 Hour") {
                            monitor.alertsMutedUntil = Date().addingTimeInterval(60 * 60)
                        }
                    }
                }
                Picker("Menu Bar Shows", selection: $monitor.menuBarReading) {
                    ForEach(MenuBarReading.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Open at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                if let message = launchAtLogin.errorMessage {
                    Text(message)
                }
                if launchAtLogin.requiresApproval || launchAtLogin.errorMessage != nil {
                    Button("Open Login Items Settings…") { launchAtLogin.openSettings() }
                }
                Divider()
                Button("Copy Report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(monitor.reportText, forType: .string)
                }
                Divider()
                Toggle("Download updates automatically", isOn: $autoUpdate)
                Toggle("Install updates on quit", isOn: $installOnQuit)
                Button(AppUpdate.updater.menuTitle ?? "Check for Updates…") { AppUpdate.updater.performMenuAction() }
                Divider()
                Text("Monitor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                Button("Quit Monitor") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .help("Alerts, menu bar, launch at login, report, updates, version, and quit")
            .accessibilityLabel("Monitor settings")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Same verdict as the alert list (20% low, 10% critical, with hysteresis).
    private func batteryTone(_ battery: BatterySnapshot) -> Tone {
        monitor.insights.first { $0.id.hasPrefix("battery|") }.map { Tone($0.severity) } ?? .healthy
    }

    private func batterySymbol(_ battery: BatterySnapshot) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        return switch battery.percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    /// Same verdict as the alert list: warm is a note, throttling a warning.
    private var thermalTone: Tone {
        monitor.insights.first { $0.id.hasPrefix("heat|") }.map { Tone($0.severity) } ?? .neutral
    }
}

// MARK: - Colour

/// The metric palette. Graphs, bars and symbols use these system colours.
enum Palette {
    static let cpu = Color.blue
    static let gpu = Color.purple
    static let disk = Color.teal
    static let download = Color.blue
    static let upload = Color.orange
}

/// Status colour. Fills (bars, symbols, washes) use the system colour. Status *words* use a
/// darker variant in light appearance: system green and orange text measure about 2.2:1 on
/// the light popover, below the 4.5:1 that small text needs.
enum Tone: Equatable {
    case neutral, healthy, warning, critical

    init(_ severity: Insight.Severity) {
        switch severity {
        case .info: self = .neutral
        case .warning: self = .warning
        case .critical: self = .critical
        }
    }

    init(_ pressure: MemorySnapshot.Pressure) {
        switch pressure {
        case .normal: self = .healthy
        case .warning: self = .warning
        case .critical: self = .critical
        }
    }

    var fill: Color {
        switch self {
        case .neutral: .secondary
        case .healthy: .green
        case .warning: .orange
        case .critical: .red
        }
    }

    var text: Color {
        switch self {
        case .neutral: .secondary
        case .healthy: Self.textGreen
        case .warning: Self.textOrange
        case .critical: Self.textRed
        }
    }

    private static let textGreen = adaptive(light: NSColor(srgbRed: 0.08, green: 0.42, blue: 0.16, alpha: 1), dark: .systemGreen)
    private static let textOrange = adaptive(light: NSColor(srgbRed: 0.64, green: 0.28, blue: 0, alpha: 1), dark: .systemOrange)
    private static let textRed = adaptive(light: NSColor(srgbRed: 0.75, green: 0.10, blue: 0.10, alpha: 1), dark: .systemRed)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Building blocks

/// One reading. Sections sit on the popover background with a hairline between them,
/// rather than a stack of filled, rounded cards.
private struct Card<Content: View, Accessory: View>: View {
    let title: String
    let value: String?
    var tone: Tone = .neutral
    var symbol: String?
    @ViewBuilder let content: Content
    @ViewBuilder let accessory: Accessory

    init(title: String, value: String?, tone: Tone = .neutral, symbol: String? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.value = value
        self.tone = tone
        self.symbol = symbol
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.monochrome)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                accessory
                if let value {
                    Text(value)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(tone.text)
                        .fixedSize()
                }
            }
            content
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Seven day columns: a filled bar for average CPU and a thin mark for the day's peak.
private struct DailyBars: View {
    let days: [DaySummary]

    var body: some View {
        VStack(spacing: 2) {
            Canvas { context, size in
                let count = max(days.count, 1)
                let slot = size.width / CGFloat(count)
                let width = min(slot * 0.55, 22)
                for (index, day) in days.enumerated() {
                    let x = slot * CGFloat(index) + (slot - width) / 2
                    let average = CGFloat(min(max(day.cpuAverage, 0), 1)) * size.height
                    let peak = CGFloat(min(max(day.cpuMax, 0), 1)) * size.height
                    context.fill(Path(roundedRect: CGRect(x: x, y: size.height - max(average, 1), width: width, height: max(average, 1)),
                                      cornerRadius: 2), with: .color(.blue))
                    context.fill(Path(CGRect(x: x, y: size.height - peak, width: width, height: 1.5)), with: .color(.blue.opacity(0.45)))
                }
            }
            HStack(spacing: 0) {
                ForEach(days) { day in
                    Text(day.day.formatted(.dateTime.weekday(.narrow)))
                        .frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(.tertiary)
        }
    }
}

extension Card where Accessory == EmptyView {
    init(title: String, value: String?, tone: Tone = .neutral, symbol: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.init(title: title, value: value, tone: tone, symbol: symbol, content: content) { EmptyView() }
    }
}

private struct Details<Content: View>: View {
    @Binding var isExpanded: Bool
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            // Built only while open: collapsed sections cost nothing on each sample.
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            }
        } label: {
            Text(label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct InsightRow: View {
    let insight: Insight

    var body: some View {
        if let action = insight.action {
            Button {
                NSWorkspace.shared.open(action.url)
            } label: {
                row(showsChevron: true)
            }
            .buttonStyle(.plain)
            .help(action.title)
            .accessibilityHint(action.title)
        } else {
            row(showsChevron: false)
        }
    }

    private func row(showsChevron: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: insight.symbol)
                .foregroundStyle(Tone(insight.severity).fill)
                .symbolRenderingMode(.monochrome)
                .frame(width: 16, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(insight.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = insight.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Right-click actions for a Top apps row. Rows are grouped by app name, so actions are
/// offered only when the name resolves to a running, regular app; never a raw signal.
private struct ProcessMenu: View {
    let name: String

    var body: some View {
        if let app = Self.runningApp(named: name) {
            Button("Show \(name)") { app.activate() }
            Divider()
            Button("Quit \(name)") { app.terminate() }
            Button("Force Quit \(name)") { app.forceTerminate() }
            Divider()
        }
        Button("Open Activity Monitor") { NSWorkspace.shared.open(Insight.Action.activityMonitor.url) }
    }

    static func runningApp(named name: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { app in
            app.activationPolicy == .regular
                && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && (app.bundleURL?.deletingPathExtension().lastPathComponent == name || app.localizedName == name)
        }
    }
}

private struct StatRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
                .gridColumnAlignment(.trailing)
        }
    }
}

/// A line of recent samples, drawn with one Canvas pass. Swift Charts looked the
/// same but cost several times more to redraw every two seconds.
private struct Sparkline: View {
    @Environment(\.colorScheme) private var colorScheme
    let values: [Double]
    let tint: Color
    let height: CGFloat

    var body: some View {
        // A light popover needs a stronger wash to read as an area at all.
        let fillOpacity = colorScheme == .dark ? 0.18 : 0.28
        Canvas { context, size in
            guard values.count > 1 else { return }
            // Newest sample sits at the right edge; history fills in from the right.
            let step = size.width / CGFloat(max(StatMonitor.historyLength - 1, 1))
            let startX = size.width - step * CGFloat(values.count - 1)
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: startX + step * CGFloat(index),
                    y: size.height * (1 - CGFloat(min(max(value, 0), 1)))
                )
                if index == 0 {
                    line.move(to: point)
                } else {
                    line.addLine(to: point)
                }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: startX, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(tint.opacity(fillOpacity)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

private struct RateGraph: View {
    let label: String
    let rate: Double
    let values: [Double]
    /// Bytes per second at the top of the graph, shared by both directions.
    let scale: Double
    let tint: Color
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(Format.rate(rate), systemImage: symbol)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.monochrome)
                .accessibilityLabel("\(label) \(Format.rate(rate))")
            Sparkline(values: values.map { $0 / scale }, tint: tint, height: 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CoreBars: View {
    let loads: [Double]

    var body: some View {
        Canvas { context, size in
            let count = loads.count
            guard count > 0 else { return }
            let gap: CGFloat = 2
            let width = max((size.width - gap * CGFloat(count - 1)) / CGFloat(count), 1)
            for (index, load) in loads.enumerated() {
                let fraction = min(max(load, 0), 1)
                let x = CGFloat(index) * (width + gap)
                let track = CGRect(x: x, y: 0, width: width, height: size.height)
                let barHeight = max(1.5, size.height * fraction)
                let bar = CGRect(x: x, y: size.height - barHeight, width: width, height: barHeight)
                context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(.primary.opacity(0.12)))
                // A busy core is still CPU, not a warning: stay blue.
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(Palette.cpu))
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

private struct UsageBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                // `.quaternary` measured about 1.25:1 against the light popover.
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule().fill(tint).frame(width: proxy.size.width * clamped)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
