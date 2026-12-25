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
    @AppStorage("showPowerDetails") private var showPowerDetails = false
    @AppStorage("showNetworkDetails") private var showNetworkDetails = false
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
            PopoverFooter(monitor: monitor, launchAtLogin: launchAtLogin)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: - Cards

    /// Every section, without the scroll view, so `--snapshot` can render it too.
    /// With nothing expanded and no alerts, all of it fits above the footer.
    var cards: some View {
        VStack(spacing: 0) {
            FamilyHeader(title: "Monitor",
                         subtitle: verdict.text,
                         statusSymbol: verdict.symbol,
                         statusColor: verdict.tone.fill)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(verdict.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            AlertsView(alerts: monitor.alerts)
            // What you open the popover for comes first: load, then the apps behind it.
            VStack(spacing: 0) {
                computeCard
                processesCard
                memoryCard
                powerCard
                networkCard
                disksCard
                notesCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: monitor.insights.map(\.id))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: monitor.recentEvents.isEmpty)
    }

    private var verdict: Verdict { monitor.verdict }

    private var computeCard: some View {
        CardSection {
            HStack(spacing: 12) {
                computeMetric("CPU", value: Format.percent(monitor.cpu), history: monitor.cpuHistory, tint: Palette.cpu)
                Divider()
                computeMetric("GPU", value: monitor.gpu.map(Format.percent) ?? "–", history: monitor.gpuHistory, tint: Palette.gpu)
            }
            .fixedSize(horizontal: false, vertical: true)
            Expandable(isExpanded: $showCoreDetails, title: "Cores and heat", isSubordinate: true) {
                HStack(spacing: 0) {
                    Text(monitor.thermalLabel).foregroundStyle(thermalTone.text)
                    if let fans = Format.fanSummary(speeds: monitor.fanSpeeds, maximums: monitor.fanMaximums) {
                        Text(" · \(fans)")
                    }
                }
            } details: {
                ForEach(monitor.coreGroups) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        StatRow("\(group.name) · \(group.coreCount) cores", Format.percent(group.load))
                        CoreBars(loads: group.coreLoads)
                    }
                }
                ForEach(Array(monitor.fanSpeeds.enumerated()), id: \.offset) { index, rpm in
                    StatRow(monitor.fanSpeeds.count > 1 ? "Fan \(index + 1)" : "Fan", Format.rpm(rpm))
                }
                if monitor.fanSpeeds.isEmpty {
                    StatRow("Fans", monitor.hasReadFans ? "No readings" : "Reading…")
                }
            }
        }
    }

    private func computeMetric(_ title: String, value: String, history: [Double], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
        let apps = RunningApps.byName()
        return CardSection {
            HStack(spacing: 8) {
                SectionTitle("Top apps")
                Spacer(minLength: 8)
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
            VStack(spacing: 0) {
                ForEach(Array(topProcesses.enumerated()), id: \.element.id) { index, process in
                    ProcessRow(process: process, value: processValue(process, isFirst: index == 0),
                               spokenValue: processSort == .cpu ? "\(Format.processCores(process.cpu)) cores" : Format.bytes(process.memory),
                               app: apps[process.name])
                }
            }
            if monitor.processes.isEmpty {
                Text("Reading…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The first row carries the unit, so the column explains itself.
    private func processValue(_ process: ProcessUsage, isFirst: Bool) -> String {
        guard processSort == .cpu else { return Format.bytes(process.memory) }
        let cores = Format.processCores(process.cpu)
        return isFirst ? "\(cores) cores" : cores
    }

    private var topProcesses: [ProcessUsage] {
        let sorted = processSort == .cpu
            ? monitor.processes.sorted { $0.cpu > $1.cpu }
            : monitor.processes.sorted { $0.memory > $1.memory }
        return Array(sorted.prefix(5))
    }

    @ViewBuilder
    private var memoryCard: some View {
        if let memory = monitor.memory {
            let tone = Tone(memory.pressure)
            CardSection {
                Expandable(isExpanded: $showMemoryDetails, title: "Memory") {
                    HStack(spacing: 0) {
                        Text("\(Format.gigabytes(memory.used).replacingOccurrences(of: " GB", with: "")) of \(Format.gigabytes(memory.total)) · ")
                        Text(memory.pressure.label).foregroundStyle(tone.text)
                    }
                } details: {
                    Sparkline(values: monitor.memoryHistory, tint: tone.fill, height: 28)
                    StatRow("Compressed", Format.bytes(memory.compressed))
                    StatRow("Cached files", Format.bytes(memory.cached))
                    StatRow("Swap", memory.swapTotal == 0 ? "None" : "\(Format.bytes(memory.swapUsed)) of \(Format.bytes(memory.swapTotal))")
                }
            }
        }
    }

    @ViewBuilder
    private var powerCard: some View {
        if let battery = monitor.battery {
            CardSection {
                Expandable(isExpanded: $showPowerDetails, title: "Power", symbol: batterySymbol(battery)) {
                    HStack(spacing: 0) {
                        Text("\(battery.percent)%").foregroundStyle(batteryTone.text)
                        Text(" · " + [battery.stateLabel, battery.remainingLabel].compactMap { $0 }.joined(separator: " · "))
                    }
                } details: {
                    if let flow = battery.flowWatts, flow.isFinite, abs(flow) >= 0.1 {
                        StatRow(flow > 0 ? "Into battery" : "From battery", Format.watts(flow))
                    }
                    if let adapter = battery.adapterWatts {
                        StatRow("Charger", "\(adapter) W")
                    }
                    if let health = battery.health {
                        StatRow("Health", "\(Format.percent(health))\(battery.cycleCount.map { " · \($0) cycles" } ?? "")")
                    }
                    if !monitor.sleepBlockers.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Keeping your Mac awake").fontWeight(.medium)
                            sleepBlockerList
                        }
                    }
                }
            }
        } else if !monitor.sleepBlockers.isEmpty {
            // Desktops have no battery, but what keeps them awake still matters.
            CardSection {
                Expandable(isExpanded: $showPowerDetails, title: "Keeping your Mac awake", symbol: "moon.zzz") {
                    Text("\(monitor.sleepBlockers.count)")
                } details: {
                    sleepBlockerList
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
        case .some(true): ("Connected", .healthy)
        case .some(false): ("Offline", .critical)
        case .none: ("Checking", .neutral)
        }
        // One shared scale with a floor, so background chatter stays near the baseline
        // and down and up can be compared at a glance.
        let peakDown = monitor.downloadHistory.max() ?? 0
        let peakUp = monitor.uploadHistory.max() ?? 0
        let scale = max(peakDown, peakUp, 100_000)
        return CardSection {
            Expandable(isExpanded: $showNetworkDetails, title: "Network", symbol: network.transport.symbolName) {
                Text(status.0).foregroundStyle(status.1.text)
            } always: {
                HStack(spacing: 12) {
                    RateGraph(label: "Download", rate: monitor.downloadRate, values: monitor.downloadHistory, scale: scale, tint: Palette.download, symbol: "arrow.down")
                    RateGraph(label: "Upload", rate: monitor.uploadRate, values: monitor.uploadHistory, scale: scale, tint: Palette.upload, symbol: "arrow.up")
                }
            } details: {
                if network.interfaceName == nil {
                    Text("No network connection")
                } else {
                    StatRow("Connection", network.displayName ?? network.transport.rawValue)
                    if let speed = network.linkSpeedBitsPerSecond { StatRow("Link speed", Format.linkSpeed(speed)) }
                    if let address = network.localAddress { StatRow("IP address", address) }
                    if let router = network.routerAddress { StatRow("Router", router) }
                    if SystemNetworkReader.isGlobalProtectInstalled {
                        StatRow("GlobalProtect", monitor.vpnStatusKnown ? (network.vpnTunnel == nil ? "Off" : "Connected") : "Checking")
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

    private var disksCard: some View {
        let shown = Array(monitor.volumes.prefix(Self.visibleVolumes))
        let more = Array(monitor.volumes.dropFirst(Self.visibleVolumes))
        return CardSection {
            HStack(spacing: 8) {
                SectionTitle("Disks")
                Spacer(minLength: 8)
                // Words, not arrows: the network section already uses arrows for down/up.
                Text("Read \(Format.rate(monitor.readRate)) · Write \(Format.rate(monitor.writeRate))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            VStack(spacing: 0) {
                ForEach(shown) { volumeRow($0) }
            }
            if !more.isEmpty {
                Expandable(isExpanded: $showAllVolumes, title: "\(more.count) more", isSubordinate: true) {
                    EmptyView()
                } details: {
                    VStack(spacing: 0) {
                        ForEach(more) { volumeRow($0) }
                    }
                }
            }
        }
    }

    private func volumeRow(_ volume: VolumeInfo) -> some View {
        // Same verdict as the alert list. A filling camera card is only a note, so it stays teal.
        let severity = monitor.alerts.first { $0.id == "disk|\(volume.id)" }?.severity
        let tone = severity.map { Tone($0) }
        return HoverRow {
            NSWorkspace.shared.open(volume.url)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Text(volume.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let now = Format.volumeFreeNow(volume) {
                    Text(now)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 8)
                UsageBar(fraction: volume.usedFraction, tint: tone?.fill ?? Palette.disk)
                    .frame(width: 64)
                Text("\(Format.capacity(volume.available)) free")
                    .monospacedDigit()
                    .foregroundStyle(tone?.text ?? .secondary)
                    .fixedSize()
                    .frame(minWidth: 68, alignment: .trailing)
                    .layoutPriority(1)
            }
        }
        .help("Open \(volume.name). \(Format.volumeExplanation(volume)).")
        .accessibilityLabel("\(volume.name), \(Format.volumeDetail(volume)), \(Format.percent(volume.usedFraction)) used")
        .accessibilityHint("Opens in Finder")
        .contextMenu {
            Button("Open in Finder") { NSWorkspace.shared.open(volume.url) }
            if !volume.isInternal {
                Button("Eject \(volume.name)") { Self.eject(volume.url) }
            }
        }
    }

    /// Notes and past events, kept below the readings: worth knowing, not worth interrupting for.
    @ViewBuilder
    private var notesCard: some View {
        let notes = monitor.notes
        let events = monitor.recentEvents
        if !notes.isEmpty || !events.isEmpty {
            let title = [notes.isEmpty ? nil : (notes.count == 1 ? "1 note" : "\(notes.count) notes"),
                         events.isEmpty ? nil : "\(events.count) recent"].compactMap { $0 }.joined(separator: " · ")
            CardSection {
                Expandable(isExpanded: $showRecentEvents, title: title, isSubordinate: true) {
                    EmptyView()
                } details: {
                    ForEach(notes) { NoteRow(insight: $0) }
                    ForEach(events) { NoteRow(insight: $0, showsTime: true) }
                }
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

    /// Same verdict as the alert list: low, critical, or losing charge on the charger.
    private var batteryTone: Tone {
        monitor.alerts.first { $0.id.hasPrefix("battery|") || $0.id == "charger" }.map { Tone($0.severity) } ?? .healthy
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

    /// Same verdict as the alert list: warm is a note, hot a warning.
    private var thermalTone: Tone {
        monitor.insights.first { $0.id.hasPrefix("heat|") }.map { Tone($0.severity) } ?? .neutral
    }
}

/// Activity Monitor and the settings menu, fixed below the scrolling sections.
/// Its own type, because optimized test builds can't link a view that exposes a `Picker` tag.
struct PopoverFooter: View {
    @Bindable var monitor: StatMonitor
    @Bindable var launchAtLogin: LaunchAtLoginController
    @AppStorage(AppUpdate.autoUpdateKey) private var autoUpdate = true
    @AppStorage(AppUpdate.installOnQuitKey) private var installOnQuit = false

    var body: some View {
        HStack {
            Button("Activity Monitor") {
                NSWorkspace.shared.open(Insight.Action.activityMonitor.url)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            Spacer()
            Menu {
                Toggle("Alerts", isOn: $monitor.notificationsEnabled)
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
                Toggle("Show updates automatically", isOn: $autoUpdate)
                Toggle("Install updates on quit", isOn: $installOnQuit)
                Button("Check for Updates…") { AppUpdate.checkNow() }
                Divider()
                Text("Monitor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                Button("Quit Monitor") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                // An accessibilityLabel on the menu makes VoiceOver read "Gear shape" instead.
                Label("Settings", systemImage: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .help("Alerts, menu bar, launch at login, report, updates, version, and quit")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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

/// One group of readings. Sections sit on the popover background with a hairline between
/// them, rather than a stack of filled, rounded cards.
private struct CardSection<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 4) { content }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .transition(.opacity)
    }
}

private struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A title, its summary on the right, and details that open underneath. The whole line is
/// the control (a system disclosure group on the Mac opens only from its triangle), and
/// details are built only while open, so collapsed sections cost nothing on each sample.
private struct Expandable<Summary: View, Always: View, Details: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isExpanded: Bool
    let title: String
    var symbol: String?
    /// A line inside a section, rather than the section's own title.
    var isSubordinate = false
    @ViewBuilder let summary: Summary
    /// Shown between the title and the details, open or closed.
    @ViewBuilder let always: Always
    @ViewBuilder let details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HoverRow(action: toggle) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(isSubordinate ? .caption : .subheadline.weight(.semibold))
                        .foregroundStyle(isSubordinate ? .secondary : .primary)
                        .fixedSize()
                    if let symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(.secondary)
                            .symbolRenderingMode(.monochrome)
                            .accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 4)
                    summary
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Hides details" : "Shows details")
            always
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) { details() }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
        }
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { isExpanded.toggle() }
    }
}

extension Expandable where Always == EmptyView {
    init(isExpanded: Binding<Bool>, title: String, symbol: String? = nil, isSubordinate: Bool = false,
         @ViewBuilder summary: () -> Summary, @ViewBuilder details: @escaping () -> Details) {
        self.init(isExpanded: isExpanded, title: title, symbol: symbol, isSubordinate: isSubordinate,
                  summary: summary, always: { EmptyView() }, details: details)
    }
}

/// A clickable line with a hover highlight that reaches a little past the text.
struct HoverRow<Label: View>: View {
    @State private var isHovered = false
    var isEnabled = true
    let action: () -> Void
    @ViewBuilder let label: Label

    init(isEnabled: Bool = true, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.isEnabled = isEnabled
        self.action = action
        self.label = label()
    }

    var body: some View {
        if isEnabled {
            Button(action: action) { line }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
        } else {
            line
        }
    }

    private var line: some View {
        label
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 17, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                    .padding(.horizontal, -6)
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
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
            Sparkline(values: values.map { $0 / scale }, tint: tint, height: 20)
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
