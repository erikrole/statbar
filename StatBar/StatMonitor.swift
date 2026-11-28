import Foundation
import Network
import Observation
import UserNotifications

/// Samples the system every two seconds. CPU, GPU and memory run all the time so the
/// menu bar and the short history are always current. Detail refreshes every 30 seconds
/// in the background and more often while the popover is open.
@MainActor
@Observable
final class StatMonitor {
    struct CoreGroupLoad: Identifiable, Equatable {
        let name: String
        let coreCount: Int
        let load: Double
        let coreLoads: [Double]
        var id: String { name }
    }

    nonisolated static let historyLength = 60
    /// One sample period for CPU, GPU, memory and network throughput. Sixty samples
    /// are about two minutes of history. The timer may slip by its tolerance.
    nonisolated static let interval: TimeInterval = 2
    /// Popover closed: let the kernel group this wake with other system timers.
    nonisolated static let idleSamplingTolerance: TimeInterval = 1
    /// Popover open: the graphs should keep moving, with a little room to coalesce.
    nonisolated static let activeSamplingTolerance: TimeInterval = 0.25

    nonisolated static func samplingTolerance(popoverVisible: Bool) -> TimeInterval {
        popoverVisible ? activeSamplingTolerance : idleSamplingTolerance
    }

    private(set) var cpu: Double = 0
    private(set) var coreGroups: [CoreGroupLoad] = []
    private(set) var gpu: Double?
    private(set) var memory: MemorySnapshot?
    private(set) var cpuHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []

    private(set) var volumes: [VolumeInfo] = []
    private(set) var readRate: Double = 0
    private(set) var writeRate: Double = 0
    private(set) var fanSpeeds: [Double] = []
    /// True after the SMC has been asked at least once. The heat section uses this to
    /// tell "still reading" from "this Mac has no fan data".
    private(set) var hasReadFans = false
    private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    private(set) var processes: [ProcessUsage] = []

    // Attention
    private(set) var insights: [Insight] = []
    private(set) var recentEvents: [Insight] = []
    var notificationsEnabled: Bool = StatMonitor.notificationPreference() {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled")
            if notificationsEnabled { Self.requestNotificationPermission() }
        }
    }
    /// Hourly history on disk. Updated every tick but published only when an hour closes.
    @ObservationIgnored private var history = StatMonitor.loadHistory()
    private(set) var historyDays: [DaySummary] = []
    @ObservationIgnored private var startupDiskTrend: (name: String, days: Double)?
    @ObservationIgnored private var lastHistorySample: Date?
    /// Off for `--report`, `--snapshot` and `--measure-idle`, which must not touch your saved history.
    @ObservationIgnored var persistsHistory = true

    private static func loadHistory() -> UsageHistory {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? UsageHistory.load() : UsageHistory()
    }

    private var engine: InsightEngine = {
        var engine = InsightEngine()
        engine.thresholds = AlertPreferences.load().thresholds()
        return engine
    }()
    /// Your own alert levels, from the Settings menu.
    var alertPreferences = AlertPreferences.load() {
        didSet {
            alertPreferences.save()
            engine.thresholds = alertPreferences.thresholds()
        }
    }
    /// "Mute alerts for 1 hour": notifications pause, the popover still shows everything.
    var alertsMutedUntil: Date? = UserDefaults.standard.object(forKey: "alertsMutedUntil") as? Date {
        didSet { UserDefaults.standard.set(alertsMutedUntil, forKey: "alertsMutedUntil") }
    }
    var alertsAreMuted: Bool { alertsMutedUntil.map { $0 > Date() } ?? false }
    /// What the status item shows beside its symbol.
    var menuBarReading: MenuBarReading = MenuBarReading(rawValue: UserDefaults.standard.string(forKey: "menuBarReading") ?? "") ?? .cpu {
        didSet {
            UserDefaults.standard.set(menuBarReading.rawValue, forKey: "menuBarReading")
            onSample?()
        }
    }
    private var hasDetail = false
    private var lastNotified: [String: Date] = [:]
    /// Alerts that became active while muted, delivered if still active when the mute ends.
    private var heldWhileMuted: Set<String> = []
    var attentionLevel: Insight.Severity? { insights.map(\.severity).max() }

    // Power (formerly PowerBar)
    private(set) var battery: BatterySnapshot?
    private(set) var sleepBlockers: [SleepBlocker] = []

    // Network (formerly NetBar)
    struct NetworkState: Equatable {
        var transport: TransportKind = .none
        var interfaceName: String?
        var displayName: String?
        var localAddress: String?
        var routerAddress: String?
        var linkSpeedBitsPerSecond: UInt64?
        var vpnTunnel: String?
    }
    private(set) var network = NetworkState()
    private(set) var internetReachable: Bool?
    private(set) var downloadRate: Double = 0
    private(set) var uploadRate: Double = 0
    private(set) var downloadHistory: [Double] = []
    private(set) var uploadHistory: [Double] = []
    /// Bytes moved on the current route, and when it came up.
    private(set) var sessionDownloadBytes: Double = 0
    private(set) var sessionUploadBytes: Double = 0
    private(set) var connectedSince: Date?
    /// Interface counters when this route came up. Counters are cumulative, so totals
    /// stay right across display sleep, when sampling pauses.
    private var sessionBaseline: InterfaceCounters?
    private let networkReader = SystemNetworkReader()
    private var lastCounters: (interface: String, counters: InterfaceCounters, at: Date)?

    private var cpuReader = CPUReader()
    private let fans = FanReader()
    private var lastIO: (read: UInt64, write: UInt64, at: Date)?
    private var samplingTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    /// Called once per sample so the menu bar can skip a redraw when nothing visible changed.
    var onSample: (() -> Void)?
    private var detailTask: Task<Void, Never>?
    private var isPopoverVisible = false
    private var detailRound = 0
    private var hasBattery = true
    /// Kernel free-space figures that the disk alerts use.
    private var alertVolumes: [VolumeInfo] = []
    private var tickCount = 0
    private var quickSampler = QuickProcessSampler()
    private var detailsInterface: String?
    private(set) var vpnStatusKnown = false
    private var isPaused = false
    private var isStarted = false
    private let detailReader: DetailReader

    typealias DetailReader = @Sendable (Bool, Bool, QuickProcessSampler) async -> DetailSnapshot?

    struct DetailSnapshot: Sendable {
        var volumes: [VolumeInfo] = []
        var alertVolumes: [VolumeInfo] = []
        var totals: (read: UInt64, write: UInt64) = (0, 0)
        var totalsAt = Date()
        var blockers: [SleepBlocker] = []
        var processes: [ProcessUsage]?
        var sampler: QuickProcessSampler?
    }

    init(detailReader: @escaping DetailReader = StatMonitor.readDetail) {
        self.detailReader = detailReader
    }

    isolated deinit {
        samplingTask?.cancel()
        pathMonitor?.cancel()
        detailTask?.cancel()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        isPaused = false
        resetSamplingBaselines()
        startPathMonitoring()
        if notificationsEnabled { Self.requestNotificationPermission() }
        tick(refreshDetail: true)
        startSampling()
    }

    private func startPathMonitoring() {
        stopPathMonitoring()
        guard !isPaused else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        // One evaluator for the life of a wake. The handler only publishes when the
        // up/down bit changes, so a repeated path callback does not wake the UI.
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, !self.isPaused, self.internetReachable != online else { return }
                self.internetReachable = online
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    private func stopPathMonitoring() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        if visible && !isPaused {
            lastIO = nil
            sampleDetail()
        }
    }

    private func tick(refreshDetail: Bool = false) {
        // The sample runs inside a Swift task, which does not drain an autorelease
        // pool each iteration. IOKit and Foundation temporaries would otherwise sit
        // in the idle footprint.
        autoreleasepool {
            sampleFast()
            recordHistory()
            thermalState = ProcessInfo.processInfo.thermalState
            // Detail every tick while you're looking, otherwise every 30 s so StatBar can
            // still notice a runaway app, a full disk or a mounted drive on its own.
            if refreshDetail || isPopoverVisible || tickCount % 15 == 0 { sampleDetail() }
            evaluateInsights()
        }
        onSample?()
    }

    private func evaluateInsights() {
        var signals = Signals()
        signals.cpu = cpu
        signals.gpu = gpu
        signals.memory = memory
        signals.thermal = thermalState
        signals.battery = battery
        signals.online = internetReachable
        signals.transport = network.transport
        signals.interfaceName = network.interfaceName
        signals.vpnConnected = vpnStatusKnown ? network.vpnTunnel != nil : nil
        signals.uploadRate = uploadRate
        signals.startupDiskFull = startupDiskTrend
        if hasDetail {
            signals.processes = processes
            signals.volumes = alertVolumes
            signals.sleepBlockers = sleepBlockers
        }
        let fresh = engine.update(signals)
        insights = engine.active
        recentEvents = engine.events
        notify(fresh)
    }

    /// Notifies once per condition, and not again for the same condition within 30 min,
    /// so something that flaps doesn't nag.
    private func notify(_ fresh: [Insight]) {
        guard notificationsEnabled, !Self.isRunningTests else { return }
        let now = Date()
        if let alertsMutedUntil, alertsMutedUntil > now {
            heldWhileMuted.formUnion(fresh.filter(\.notifies).map(\.id))
            return
        }
        var due = fresh
        if !heldWhileMuted.isEmpty {
            due += insights.filter { heldWhileMuted.contains($0.id) && !fresh.contains($0) }
            heldWhileMuted = []
        }
        for insight in due where insight.notifies {
            if let last = lastNotified[insight.id], now.timeIntervalSince(last) < 30 * 60 { continue }
            lastNotified[insight.id] = now
            let content = UNMutableNotificationContent()
            content.title = insight.title
            if let detail = insight.detail { content.body = detail }
            content.interruptionLevel = insight.severity == .critical ? .timeSensitive : .active
            let request = UNNotificationRequest(identifier: insight.id, content: content, trigger: nil)
            Task { try? await UNUserNotificationCenter.current().add(request) }
        }
    }

    static func requestNotificationPermission() {
        guard !isRunningTests else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static func notificationPreference(in defaults: UserDefaults = .standard) -> Bool {
        // Command-line overrides live in NSArgumentDomain as strings. bool(forKey:)
        // interprets those as well as persisted Bool values without changing either.
        defaults.object(forKey: "notificationsEnabled") == nil || defaults.bool(forKey: "notificationsEnabled")
    }

    private func recordHistory(now: Date = Date()) {
        // Count the real time since the last sample (capped), so a slow tick doesn't undercount bytes.
        let seconds = lastHistorySample.map { min(max(now.timeIntervalSince($0), 0), Self.interval * 5) } ?? Self.interval
        lastHistorySample = now
        let startup = volumes.first { $0.url.path == "/" } ?? volumes.first(where: \.isInternal)
        let closed = history.record(cpu: cpu, memory: memory?.usedFraction, downloadRate: downloadRate, uploadRate: uploadRate,
                                    seconds: seconds, startupFree: startup?.available, at: now)
        if closed || historyDays.isEmpty {
            if closed, persistsHistory, !Self.isRunningTests { history.save() }
            historyDays = history.days(7)
            startupDiskTrend = startup.flatMap { volume in
                history.daysUntilStartupFull(now: now).map { (volume.name, $0) }
            }
        }
    }

    private func sampleFast() {
        let loads = cpuReader.sample()
        if !loads.isEmpty {
            cpu = loads.reduce(0, +) / Double(loads.count)
            var index = 0
            coreGroups = cpuReader.groups.map { group in
                let slice = Array(loads[min(index, loads.count)..<min(index + group.coreCount, loads.count)])
                index += group.coreCount
                let load = slice.isEmpty ? 0 : slice.reduce(0, +) / Double(slice.count)
                return CoreGroupLoad(name: group.name, coreCount: group.coreCount, load: load, coreLoads: slice)
            }
            Self.append(cpu, to: &cpuHistory)
        }
        gpu = GPUReader.utilization()
        if let gpu { Self.append(gpu, to: &gpuHistory) }
        memory = MemoryReader.read()
        if let memory { Self.append(memory.usedFraction, to: &memoryHistory) }
        // Battery state changes slowly; every fifth tick (10 s) is plenty, and always
        // while the popover is open.
        tickCount &+= 1
        if hasBattery && (battery == nil || isPopoverVisible || tickCount % 5 == 0) {
            battery = PowerReader.battery()
            // Desktops have no battery; stop asking after the first empty answer.
            if battery == nil { hasBattery = false }
        }
        sampleNetworkRates()
    }

    /// Route and throughput every tick, so the graphs have history when the popover opens.
    private func sampleNetworkRates() {
        let route = networkReader.activeRoute()
        let routeChanged = route.interfaceName != network.interfaceName
        let identity = route.interfaceName.flatMap { name in
            name != detailsInterface ? networkReader.identity(forBSDName: name) : nil
        }
        let counters = route.interfaceName.flatMap { networkReader.counters(for: $0) }
        applyNetworkSample(route: route, identity: identity, counters: counters, at: Date())
        if routeChanged { sampleNetworkDetails() }
    }

    /// Applies one route/counter sample, also used by deterministic disconnect tests.
    func applyNetworkSample(route: ActiveRoute, identity: InterfaceIdentity?, counters: InterfaceCounters?, at now: Date) {
        if route.interfaceName != network.interfaceName || route.interfaceName == nil {
            network = NetworkState()
            // A new physical route says nothing about whether the VPN survived it.
            // Wait for a fresh VPN read before emitting connection events.
            vpnStatusKnown = route.interfaceName == nil
            detailsInterface = nil
            lastCounters = nil
            downloadRate = 0
            uploadRate = 0
            sessionDownloadBytes = 0
            sessionUploadBytes = 0
            sessionBaseline = nil
            connectedSince = route.interfaceName == nil ? nil : now
        }
        network.interfaceName = route.interfaceName
        network.routerAddress = route.routerAddress
        if route.interfaceName != nil, network.transport == .none { network.transport = .other }
        // Keep the connection kind in step with the route right away, not on the next
        // 30 s detail round, so events and labels name the right connection.
        if let name = route.interfaceName, let identity {
            detailsInterface = name
            network.transport = identity.transport
            network.displayName = identity.displayName
        }
        guard let name = route.interfaceName else {
            Self.append(0, to: &downloadHistory)
            Self.append(0, to: &uploadHistory)
            return
        }
        if let counters {
            if let last = lastCounters, last.interface == name {
                let elapsed = max(now.timeIntervalSince(last.at), 0.5)
                downloadRate = counterRate(from: last.counters.receivedBytes, to: counters.receivedBytes, over: elapsed)
                uploadRate = counterRate(from: last.counters.sentBytes, to: counters.sentBytes, over: elapsed)
                Self.append(downloadRate, to: &downloadHistory)
                Self.append(uploadRate, to: &uploadHistory)
            }
            if let base = sessionBaseline,
               counters.receivedBytes >= base.receivedBytes, counters.sentBytes >= base.sentBytes {
                sessionDownloadBytes = Double(counters.receivedBytes - base.receivedBytes)
                sessionUploadBytes = Double(counters.sentBytes - base.sentBytes)
            } else {
                // First reading on this route, or the interface reset its counters.
                sessionBaseline = counters
                sessionDownloadBytes = 0
                sessionUploadBytes = 0
            }
            lastCounters = (name, counters, now)
        } else {
            downloadRate = 0
            uploadRate = 0
            lastCounters = nil
            Self.append(0, to: &downloadHistory)
            Self.append(0, to: &uploadHistory)
        }
    }

    /// Fan RPM only appears in the popover. Polling the SMC on the background detail
    /// round would wake it every half minute for a number nobody is looking at.
    private func readFansIfNeeded() {
        guard Self.shouldReadFans(popoverVisible: isPopoverVisible, hasReadFans: hasReadFans) else { return }
        fanSpeeds = fans?.speeds() ?? []
        hasReadFans = true
    }

    /// The idle detail round must not touch the SMC. The first read still runs so a
    /// fanless Mac is not stuck on "Reading fans…", and an open popover keeps RPM live.
    nonisolated static func shouldReadFans(popoverVisible: Bool, hasReadFans: Bool) -> Bool {
        popoverVisible || !hasReadFans
    }

    /// Interface names, addresses, link speed and VPN change rarely; read them with the popover open.
    private func sampleNetworkDetails() {
        guard let name = network.interfaceName else { return }
        // The interface's kind and display name only change when the interface does, and
        // looking them up walks every network interface (~4 ms), so cache them per name.
        if detailsInterface != name { refreshInterfaceIdentity(name) }
        let localAddress = networkReader.localIPv4Address(for: name)
        let linkSpeed = network.transport == .ethernet && isPopoverVisible
            ? networkReader.activeEthernetConnections().first { $0.interfaceName == name }?.linkSpeedBitsPerSecond
            : (network.transport == .ethernet ? network.linkSpeedBitsPerSecond : nil)
        let vpn = networkReader.globalProtectStatus()
        applyNetworkDetails(localAddress: localAddress, linkSpeed: linkSpeed, vpn: vpn)
    }

    func applyNetworkDetails(localAddress: String?, linkSpeed: UInt64?, vpn: (known: Bool, tunnel: String?)) {
        network.localAddress = localAddress
        network.linkSpeedBitsPerSecond = linkSpeed
        if vpn.known {
            network.vpnTunnel = vpn.tunnel
            vpnStatusKnown = true
        }
    }

    private func refreshInterfaceIdentity(_ name: String) {
        guard let identity = networkReader.identity(forBSDName: name) else { return }
        detailsInterface = name
        network.transport = identity.transport
        network.displayName = identity.displayName
        network.linkSpeedBitsPerSecond = nil
    }

    private func sampleDetail() {
        // Synchronous OS reads cannot be forcibly cancelled. Keep their slot until they
        // return, even across pause/resume, so a stalled drive cannot accumulate tasks.
        guard !isPaused else { return }
        readFansIfNeeded()
        sampleNetworkDetails()
        guard detailTask == nil else { return }
        // Volumes, disk counters, sleep assertions and `ps` can each block for a while
        // (a waking external drive, a busy system), so they run off the main thread and
        // a slow round is skipped rather than piled up.
        detailRound &+= 1
        let round = detailRound
        // With the popover open: Finder-accurate free space and the full `ps` list.
        // In the background: the cheaper kernel mount table and libproc.
        let thorough = isPopoverVisible
        // `ps` costs ~55 ms, so even with the popover open the app list refreshes every 10 s.
        let refreshProcesses = !thorough || !hasDetail || processes.isEmpty || tickCount % 5 == 0
        let sampler = quickSampler
        let reader = detailReader
        detailTask = Task.detached(priority: .utility) { [weak self] in
            let snapshot = await reader(thorough, refreshProcesses, sampler)
            let cancelled = Task.isCancelled
            await self?.completeDetail(round: round, snapshot: cancelled ? nil : snapshot)
        }
    }

    nonisolated private static func readDetail(thorough: Bool, refreshProcesses: Bool, sampler: QuickProcessSampler) async -> DetailSnapshot? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            var sampler = sampler
            guard !Task.isCancelled else { return nil }
            // Alerts always judge free space from the kernel figure, so opening the popover
            // (which shows Finder's figure, including purgeable space) can't flip them.
            let quick = DiskReader.quickVolumes()
            guard !Task.isCancelled else { return nil }
            let volumes = thorough ? DiskReader.volumes() : quick
            guard !Task.isCancelled else { return nil }
            let totals = DiskReader.ioTotals()
            let totalsAt = Date()
            let blockers = PowerReader.sleepBlockers()
            guard !Task.isCancelled else { return nil }
            var processes: [ProcessUsage]?
            if refreshProcesses {
                processes = thorough ? ProcessReader.sample() : sampler.sample()
            }
            return DetailSnapshot(volumes: volumes, alertVolumes: quick, totals: totals, totalsAt: totalsAt,
                                  blockers: blockers, processes: processes, sampler: thorough ? nil : sampler)
        }
    }

    private func completeDetail(round: Int, snapshot: DetailSnapshot?) {
        detailTask = nil
        guard round == detailRound, !isPaused else {
            if isStarted && !isPaused { sampleDetail() }
            return
        }
        guard let snapshot else { return }
        applyDetail(round: round, volumes: snapshot.volumes, alertVolumes: snapshot.alertVolumes,
                    totals: snapshot.totals, totalsAt: snapshot.totalsAt, blockers: snapshot.blockers,
                    processes: snapshot.processes, sampler: snapshot.sampler)
    }

    private func applyDetail(
        round: Int,
        volumes: [VolumeInfo],
        alertVolumes: [VolumeInfo],
        totals: (read: UInt64, write: UInt64),
        totalsAt now: Date,
        blockers: [SleepBlocker],
        processes: [ProcessUsage]?,
        sampler: QuickProcessSampler?
    ) {
        // Pausing invalidates the round even if an OS call ignores cancellation.
        guard round == detailRound else { return }
        if let sampler { quickSampler = sampler }
        hasDetail = true
        self.volumes = volumes
        self.alertVolumes = alertVolumes
        if let lastIO {
            let elapsed = max(now.timeIntervalSince(lastIO.at), 0.5)
            readRate = counterRate(from: lastIO.read, to: totals.read, over: elapsed)
            writeRate = counterRate(from: lastIO.write, to: totals.write, over: elapsed)
        }
        lastIO = (totals.read, totals.write, now)
        sleepBlockers = blockers
        if let processes { self.processes = processes }
    }

    /// Stops sampling while the displays sleep, so StatBar costs nothing overnight.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            // Keep the partial hour across sleep; the gap itself isn't counted.
            if persistsHistory, !Self.isRunningTests { history.save() }
            lastHistorySample = nil
            samplingTask?.cancel()
            samplingTask = nil
            stopPathMonitoring()
            detailTask?.cancel()
            detailRound &+= 1
        } else {
            resetSamplingBaselines()
            if isStarted {
                startPathMonitoring()
                tick(refreshDetail: true)
                startSampling()
            }
        }
    }

    func stop() {
        setPaused(true)
        isStarted = false
    }

    private func resetSamplingBaselines() {
        lastIO = nil
        lastCounters = nil
        readRate = 0
        writeRate = 0
        downloadRate = 0
        uploadRate = 0
        cpuReader.reset()
        quickSampler = QuickProcessSampler()
        hasDetail = false
        engine.resetPending()
    }

    /// One sleep for every reading. Tolerance lets the kernel coalesce the wake;
    /// it is larger while the popover is closed.
    private func startSampling() {
        samplingTask?.cancel()
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                let tolerance = Self.samplingTolerance(popoverVisible: self?.isPopoverVisible == true)
                try? await Task.sleep(for: .seconds(Self.interval), tolerance: .seconds(tolerance))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private static func append(_ value: Double, to history: inout [Double]) {
        history.append(value.isFinite ? max(0, value) : 0)
        if history.count > historyLength { history.removeFirst(history.count - historyLength) }
    }

    // MARK: - Menu bar text

    /// What the status item actually draws. Equal values must not touch the button:
    /// assigning an image or title marks the menu bar dirty in WindowServer.
    var menuBarPresentation: MenuBarPresentation {
        var presentation = MenuBarPresentation.make(cpu: cpu, memory: memory?.usedFraction, reading: menuBarReading,
                                                    attention: attentionLevel, topInsightID: insights.first?.id, graph: menuBarReading == .graph ? cpuHistory : nil)
        // The tooltip reads CPU; when the title doesn't, key on CPU so it stays current.
        if menuBarReading != .cpu { presentation.tooltipKey = Format.percentValue(cpu) }
        return presentation
    }

    /// Tooltip and VoiceOver label: what needs attention first, then the readings.
    var accessibilitySummary: String {
        var parts: [String] = []
        if let top = insights.first { parts.append(top.title) }
        parts.append("CPU \(Format.percentValue(cpu).map(String.init) ?? "unavailable") percent")
        if let gpu, let value = Format.percentValue(gpu) {
            parts.append("GPU \(value) percent")
        }
        if let memory { parts.append("memory pressure \(memory.pressure.label.lowercased())") }
        return "Monitor: " + parts.joined(separator: ", ")
    }

    var thermalLabel: String { Format.thermal(thermalState) }

    /// Fixed worst-case state for `--snapshot-fixture`: every status that the live Mac
    /// rarely shows at once (critical heat, actionable alerts, five volumes with long names,
    /// no battery, no GPU reading, sleep blockers). Diagnostic only; never sampled over.
    func loadSnapshotFixture(now: Date = Date()) {
        cpu = 0.83
        cpuHistory = (0..<Self.historyLength).map { 0.4 + 0.4 * sin(Double($0) / 6) }
        coreGroups = [
            CoreGroupLoad(name: "Super", coreCount: 6, load: 0.95, coreLoads: [1, 0.98, 0.97, 0.9, 0.93, 0.95]),
            CoreGroupLoad(name: "Performance", coreCount: 12, load: 0.7, coreLoads: (0..<12).map { 0.4 + Double($0) / 24 }),
        ]
        gpu = nil
        gpuHistory = []
        memory = MemorySnapshot(total: 128 << 30, used: 118 << 30, compressed: 22 << 30, cached: 4 << 30,
                                swapUsed: 9 << 30, swapTotal: 12 << 30, pressure: .warning)
        memoryHistory = (0..<Self.historyLength).map { 0.75 + Double($0) / 400 }
        thermalState = .critical
        fanSpeeds = [4_812, 5_120]
        hasReadFans = true
        battery = nil
        sleepBlockers = [
            SleepBlocker(process: "Adobe Media Encoder", reason: "Rendering 14 items to the Media share; preventing idle sleep until the queue finishes", preventsDisplaySleep: false),
            SleepBlocker(process: "Zoom", reason: "In a meeting", preventsDisplaySleep: true),
        ]
        network = NetworkState(transport: .ethernet, interfaceName: "en0", displayName: "Thunderbolt Ethernet Slot 1",
                               localAddress: "10.0.0.42", routerAddress: "10.0.0.1", linkSpeedBitsPerSecond: 10_000_000_000)
        internetReachable = true
        vpnStatusKnown = true
        downloadRate = 48_000_000
        uploadRate = 1_200_000
        downloadHistory = (0..<Self.historyLength).map { $0 % 7 == 0 ? 60_000_000 : 8_000_000 }
        uploadHistory = (0..<Self.historyLength).map { _ in 1_000_000 }
        sessionDownloadBytes = 182_000_000_000
        sessionUploadBytes = 3_400_000_000
        connectedSince = now.addingTimeInterval(-5 * 3600)
        let gb: Int64 = 1_000_000_000
        volumes = [
            VolumeInfo(id: "/", name: "Macintosh HD", url: URL(filePath: "/"), total: 2_000 * gb, available: 38 * gb, isInternal: true),
            VolumeInfo(id: "/Volumes/Media", name: "Media", url: URL(filePath: "/Volumes/Media"), total: 8_000 * gb, available: 2_400 * gb, isInternal: false),
            VolumeInfo(id: "/Volumes/Football 2026 Season Archive Camera Cards", name: "Football 2026 Season Archive Camera Cards", url: URL(filePath: "/Volumes/X"), total: 4_000 * gb, available: 120 * gb, isInternal: false),
            VolumeInfo(id: "/Volumes/Scratch", name: "Scratch", url: URL(filePath: "/Volumes/Scratch"), total: 1_000 * gb, available: 700 * gb, isInternal: false),
            VolumeInfo(id: "/Volumes/Untitled", name: "Untitled", url: URL(filePath: "/Volumes/Untitled"), total: 64 * gb, available: 60 * gb, isInternal: false),
        ]
        readRate = 1_480_000_000
        writeRate = 912_000_000
        processes = [
            ProcessUsage(name: "Adobe After Effects 2026 (Beta) Render Engine", cpu: 1_178, memory: 41 << 30, count: 14),
            ProcessUsage(name: "Xcode", cpu: 240, memory: 9 << 30, count: 9),
            ProcessUsage(name: "Google Chrome", cpu: 64, memory: 12 << 30, count: 31),
            ProcessUsage(name: "WindowServer", cpu: 30, memory: 2 << 30, count: 1),
            ProcessUsage(name: "Finder", cpu: 2, memory: 300 << 20, count: 1),
            ProcessUsage(name: "Monitor", cpu: 0.4, memory: 60 << 20, count: 1),
        ]
        insights = [
            Insight(id: "disk|/", severity: .critical, symbol: "externaldrive.badge.exclamationmark",
                    title: "Macintosh HD is almost full", detail: "38 GB free of 2 TB.", since: now,
                    notifies: true, action: .storageSettings),
            Insight(id: "heat|hot", severity: .warning, symbol: "thermometer.high",
                    title: "Your Mac is throttling to cool down",
                    detail: "Adobe After Effects 2026 (Beta) Render Engine is the busiest app (12 cores).",
                    since: now, notifies: true, action: .activityMonitor),
            Insight(id: "runaway|Xcode", severity: .info, symbol: "flame", title: "Xcode is busy",
                    detail: "2.4 cores for 12 min. Expected during a render or export.", since: now,
                    notifies: false, action: .activityMonitor),
        ]
        recentEvents = [
            Insight(id: "event|2", severity: .warning, symbol: "wifi.slash", title: "Went offline", detail: nil,
                    since: now.addingTimeInterval(-600), notifies: false),
            Insight(id: "event|1", severity: .info, symbol: "externaldrive.badge.plus", title: "Media mounted",
                    detail: "2.4 TB free", since: now.addingTimeInterval(-1_800), notifies: false),
        ]
    }

    /// Every reading as plain text, for `--report` and Settings ▸ Copy Report.
    var reportText: String {
        var lines: [String] = []
        for insight in insights {
            lines.append("NOW   [\(insight.severity)] \(insight.title)\(insight.detail.map { " — \($0)" } ?? "")")
        }
        lines.append("CPU   \(Format.percent(cpu))")
        for group in coreGroups {
            lines.append("  \(group.name) (\(group.coreCount) cores)  \(Format.percent(group.load))")
        }
        lines.append("GPU   " + (gpu.map(Format.percent) ?? "unavailable"))
        if let memory {
            lines.append("MEM   \(Format.bytes(memory.used)) of \(Format.bytes(memory.total)), pressure \(memory.pressure.label), compressed \(Format.bytes(memory.compressed)), swap \(Format.bytes(memory.swapUsed)) of \(Format.bytes(memory.swapTotal))")
        }
        if let battery {
            lines.append("POWER \(battery.percent)%, \(battery.stateLabel)\(battery.remainingLabel.map { ", \($0)" } ?? ""), flow \(battery.flowWatts.map(Format.signedWatts) ?? "n/a"), charger \(battery.adapterWatts.map { "\($0) W" } ?? "none"), health \(battery.health.map(Format.percent) ?? "n/a"), \(battery.cycleCount ?? 0) cycles")
        }
        for blocker in sleepBlockers {
            lines.append("AWAKE \(blocker.process): \(blocker.reason)")
        }
        lines.append("NET   \(internetReachable == true ? "online" : "offline/checking") via \(network.displayName ?? network.transport.rawValue) (\(network.interfaceName ?? "-")) \(network.localAddress ?? ""), router \(network.routerAddress ?? "-"), VPN \(network.vpnTunnel ?? "off"), down \(Format.rate(downloadRate)), up \(Format.rate(uploadRate))")
        for volume in volumes {
            lines.append("DISK  \(volume.name): \(Format.diskBytes(volume.available)) free of \(Format.diskBytes(volume.total))")
        }
        lines.append("IO    read \(Format.rate(readRate)), write \(Format.rate(writeRate))")
        lines.append("HEAT  \(thermalLabel); fans " + (fanSpeeds.isEmpty ? "none reported" : fanSpeeds.map { Format.rpm($0) }.joined(separator: ", ")))
        for process in processes.sorted(by: { $0.cpu > $1.cpu }).prefix(5) {
            lines.append("TOP   \(process.name)  \(Format.processPercent(process.cpu)) CPU, \(Format.bytes(process.memory))")
        }
        return lines.joined(separator: "\n")
    }
}

enum MenuBarAttention: Hashable {
    case none, warning, critical

    /// Warning and critical differ in shape as well as colour.
    var symbolName: String { symbolName(for: .cpu) }

    func symbolName(for reading: MenuBarReading) -> String {
        switch self {
        case .none: reading == .memory ? "memorychip" : "gauge.with.dots.needle.33percent"
        case .warning: "exclamationmark.triangle"
        case .critical: "exclamationmark.triangle.fill"
        }
    }
}

enum MenuBarReading: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, iconOnly, graph
    var id: Self { self }

    var label: String {
        switch self {
        case .graph: "CPU graph"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .iconOnly: "Icon only"
        }
    }
}

struct MenuBarPresentation: Equatable {
    var title: String
    var attention: MenuBarAttention
    /// Graph mode: the last samples as 0–8 bar heights, so the image only redraws when a bar changes.
    var graph: [UInt8]? = nil

    static let graphBars = 14

    var reading: MenuBarReading = .cpu
    /// The top insight's stable id, so the tooltip refreshes when the reason changes
    /// without redrawing for every changing number in its title.
    var topInsightID: String?
    /// Changes when the tooltip's figures change but the title doesn't show them.
    /// Only the tooltip is refreshed then; the title and image stay untouched.
    var tooltipKey: Int?

    static func make(cpu: Double, memory: Double? = nil, reading: MenuBarReading = .cpu,
                     attention: Insight.Severity?, topInsightID: String? = nil, graph history: [Double]? = nil) -> MenuBarPresentation {
        let level: MenuBarAttention = switch attention {
        case .critical: .critical
        case .warning: .warning
        default: .none
        }
        let graph = level == .none ? history.map { values in
            let recent = values.suffix(graphBars).map { UInt8((min(max($0.isFinite ? $0 : 0, 0), 1) * 8).rounded()) }
            return Array(repeating: 0, count: graphBars - recent.count) + recent
        } : nil
        let title = switch reading {
        case .cpu: Format.menuBarPercent(cpu)
        case .memory: memory.map(Format.menuBarPercent) ?? Format.menuBarPercent(.nan)
        case .graph, .iconOnly: ""
        }
        return MenuBarPresentation(title: graph == nil ? title : "", attention: level, graph: graph, reading: reading, topInsightID: topInsightID)
    }
}
