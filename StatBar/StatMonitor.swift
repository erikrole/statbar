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
    private(set) var fanMaximums: [Double] = []
    /// True after the SMC has been asked at least once. The heat section uses this to
    /// tell "still reading" from "this Mac has no fan data".
    private(set) var hasReadFans = false
    private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    private(set) var processes: [ProcessUsage] = []
    /// True while the list is `ps`'s own long-running averages, shown so the popover isn't
    /// empty in the moment after launch or wake. Alerts never judge those.
    private(set) var processesAreProvisional = false

    // Attention
    private(set) var insights: [Insight] = []
    private(set) var recentEvents: [Insight] = []
    var notificationsEnabled: Bool = StatMonitor.notificationPreference() {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled")
            if notificationsEnabled { Self.requestNotificationPermission() }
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
    /// Tweaks ▸ Menu Bar opt-in, read from the Tweaks domain and never written here.
    /// When on, the item shows only its symbol and widens to CPU + GPU under sustained load.
    @ObservationIgnored var compactMenuBar = false {
        didSet {
            guard compactMenuBar != oldValue else { return }
            loadTracker.reset()
            onSample?()
        }
    }
    @ObservationIgnored private(set) var loadTracker = HeavyLoadTracker()
    private var engine = InsightEngine()
    private var hasDetail = false
    private var notificationSchedule = NotificationSchedule()
    var attentionLevel: Insight.Severity? { insights.map(\.severity).max() }
    /// Warnings and worse, most serious first.
    var alerts: [Insight] { insights.filter { $0.severity >= .warning } }
    var notes: [Insight] { insights.filter { $0.severity == .info } }

    var verdict: Verdict {
        func recent(_ history: [Double]) -> Double? {
            let samples = history.suffix(Verdict.window)
            return samples.isEmpty ? nil : samples.reduce(0, +) / Double(samples.count)
        }
        return Verdict.make(attention: attentionLevel, noteCount: notes.count, thermal: thermalState,
                            cpu: recent(cpuHistory) ?? 0, gpu: gpu == nil ? nil : recent(gpuHistory),
                            coreCount: coreGroups.map(\.coreCount).reduce(0, +), processes: processes)
    }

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
    private var lastCounters: InterfaceCounters?
    private var lastRateSampleAt: Date?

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
    private var tickCount = 0
    private var quickSampler = QuickProcessSampler()
    private var capacity = CapacityCache()
    /// The popover opened: refresh the app list now, not at the next ten-second turn.
    private var wantsProcesses = false
    /// The popover opened while a detail read was running: read again when it returns.
    private var detailIsQueued = false
    private var detailsInterface: String?
    private(set) var vpnStatusKnown = false
    private var isPaused = false
    private var isStarted = false
    private let detailReader: DetailReader

    typealias DetailReader = @Sendable (DetailRequest) async -> DetailSnapshot?

    struct DetailRequest: Sendable {
        var popoverVisible: Bool
        var refreshProcesses: Bool
        /// Nothing is listed yet, so `ps`'s averages are better than an empty list.
        var needsAnyProcesses: Bool
        var sampler: QuickProcessSampler
        var capacity: CapacityCache
    }

    struct DetailSnapshot: Sendable {
        var volumes: [VolumeInfo] = []
        var totals: (read: UInt64, write: UInt64) = (0, 0)
        var totalsAt = Date()
        var blockers: [SleepBlocker] = []
        var processes: [ProcessUsage]?
        var processesAreProvisional = false
        var sampler: QuickProcessSampler?
        var capacity: CapacityCache?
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
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, let monitor, self.pathMonitor === monitor, self.internetReachable != online else { return }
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
            wantsProcesses = true
            detailIsQueued = detailTask != nil
            sampleDetail()
        }
    }

    private func tick(refreshDetail: Bool = false) {
        // The sample runs inside a Swift task, which does not drain an autorelease
        // pool each iteration. IOKit and Foundation temporaries would otherwise sit
        // in the idle footprint.
        autoreleasepool {
            sampleFast()
            if compactMenuBar { loadTracker.update(cpu: cpu, gpu: gpu, now: Date()) }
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
        if hasDetail {
            if !processesAreProvisional { signals.processes = processes }
            signals.volumes = volumes
            signals.sleepBlockers = sleepBlockers
        }
        let fresh = engine.update(signals)
        insights = engine.active
        recentEvents = engine.events
        notify(fresh)
    }

    struct NotificationSchedule {
        private var lastNotified: [String: Date] = [:]
        private var heldWhileMuted: Set<String> = []

        mutating func due(fresh: [Insight], active: [Insight], mutedUntil: Date?, at now: Date) -> [Insight] {
            if let mutedUntil, mutedUntil > now {
                heldWhileMuted.formUnion(fresh.filter(\.notifies).map(\.id))
                return []
            }
            var candidates = fresh
            if !heldWhileMuted.isEmpty {
                candidates += active.filter { heldWhileMuted.contains($0.id) }
                heldWhileMuted.removeAll()
            }
            return candidates.filter { insight in
                guard insight.notifies else { return false }
                if let last = lastNotified[insight.id], now.timeIntervalSince(last) < 30 * 60 { return false }
                lastNotified[insight.id] = now
                return true
            }
        }
    }

    private func notify(_ fresh: [Insight]) {
        guard notificationsEnabled, !Self.isRunningTests else { return }
        for insight in notificationSchedule.due(fresh: fresh, active: insights, mutedUntil: alertsMutedUntil, at: Date()) {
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
            lastRateSampleAt = nil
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
        guard route.interfaceName != nil else {
            Self.append(0, to: &downloadHistory)
            Self.append(0, to: &uploadHistory)
            return
        }
        if let counters {
            if let last = lastCounters, let lastRateSampleAt {
                let elapsed = max(now.timeIntervalSince(lastRateSampleAt), 0.5)
                downloadRate = counterRate(from: last.receivedBytes, to: counters.receivedBytes, over: elapsed)
                uploadRate = counterRate(from: last.sentBytes, to: counters.sentBytes, over: elapsed)
                Self.append(downloadRate, to: &downloadHistory)
                Self.append(uploadRate, to: &uploadHistory)
            }
            if let base = sessionBaseline, let lastCounters,
               counters.receivedBytes >= lastCounters.receivedBytes, counters.sentBytes >= lastCounters.sentBytes {
                sessionDownloadBytes = Double(counters.receivedBytes - base.receivedBytes)
                sessionUploadBytes = Double(counters.sentBytes - base.sentBytes)
            } else {
                // First reading on this route, or the interface reset its counters.
                sessionBaseline = counters
                sessionDownloadBytes = 0
                sessionUploadBytes = 0
            }
            lastCounters = counters
            lastRateSampleAt = now
        } else {
            downloadRate = 0
            uploadRate = 0
            lastRateSampleAt = nil
            Self.append(0, to: &downloadHistory)
            Self.append(0, to: &uploadHistory)
        }
    }

    /// Fan RPM only appears in the popover. Polling the SMC on the background detail
    /// round would wake it every half minute for a number nobody is looking at.
    private func readFansIfNeeded() {
        guard Self.shouldReadFans(popoverVisible: isPopoverVisible, hasReadFans: hasReadFans) else { return }
        fanSpeeds = fans?.speeds() ?? []
        if !hasReadFans { fanMaximums = fans?.maximums() ?? [] }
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
        detailIsQueued = false
        // Both modes read the same sources, so opening the popover never changes a figure.
        // Open, it also asks `ps` (~55 ms) about other users' processes, every 10 s.
        let request = DetailRequest(
            popoverVisible: isPopoverVisible,
            refreshProcesses: !isPopoverVisible || wantsProcesses || !hasDetail || processes.isEmpty
                || processesAreProvisional || tickCount % 5 == 0,
            needsAnyProcesses: isPopoverVisible && processes.isEmpty,
            sampler: quickSampler,
            capacity: capacity
        )
        let reader = detailReader
        detailTask = Task.detached(priority: .utility) { [weak self] in
            let snapshot = await reader(request)
            let cancelled = Task.isCancelled
            await self?.completeDetail(round: round, request: request, snapshot: cancelled ? nil : snapshot)
        }
    }

    nonisolated private static func readDetail(_ request: DetailRequest) async -> DetailSnapshot? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            var request = request
            let mounted = DiskReader.quickVolumes()
            guard !Task.isCancelled else { return nil }
            let volumes = request.capacity.apply(to: mounted, maxAge: request.popoverVisible ? 30 : 300)
            guard !Task.isCancelled else { return nil }
            let totals = DiskReader.ioTotals()
            let totalsAt = Date()
            let blockers = PowerReader.sleepBlockers()
            guard !Task.isCancelled else { return nil }
            var processes: [ProcessUsage]?
            var isProvisional = false
            if request.refreshProcesses {
                processes = request.sampler.sample(minimumInterval: QuickProcessSampler.minimumInterval)
                if let mine = processes, request.popoverVisible {
                    processes = ProcessReader.merge(mine, ProcessReader.sample(excluding: request.sampler.coveredPIDs))
                } else if processes == nil, request.needsAnyProcesses {
                    processes = ProcessReader.sample()
                    isProvisional = true
                }
            }
            return DetailSnapshot(volumes: volumes, totals: totals, totalsAt: totalsAt, blockers: blockers,
                                  processes: processes, processesAreProvisional: isProvisional,
                                  sampler: request.sampler, capacity: request.capacity)
        }
    }

    private func completeDetail(round: Int, request: DetailRequest, snapshot: DetailSnapshot?) {
        detailTask = nil
        guard round == detailRound, !isPaused else {
            if isStarted && !isPaused { sampleDetail() }
            return
        }
        guard let snapshot else { return }
        if let sampler = snapshot.sampler { quickSampler = sampler }
        hasDetail = true
        if let capacity = snapshot.capacity { self.capacity = capacity }
        volumes = snapshot.volumes
        if let last = lastIO, snapshot.totalsAt.timeIntervalSince(last.at) < 0.5 {
            // Two rounds back to back: too short to measure, so keep the earlier baseline.
        } else {
            if let lastIO {
                let elapsed = snapshot.totalsAt.timeIntervalSince(lastIO.at)
                readRate = counterRate(from: lastIO.read, to: snapshot.totals.read, over: elapsed)
                writeRate = counterRate(from: lastIO.write, to: snapshot.totals.write, over: elapsed)
            }
            lastIO = (snapshot.totals.read, snapshot.totals.write, snapshot.totalsAt)
        }
        sleepBlockers = snapshot.blockers
        if let processes = snapshot.processes {
            self.processes = processes
            processesAreProvisional = snapshot.processesAreProvisional
            // A background round that was already running lacks other users' processes.
            if request.popoverVisible && !processesAreProvisional { wantsProcesses = false }
        }
        if detailIsQueued { sampleDetail() }
    }

    /// Stops sampling while the displays sleep, so StatBar costs nothing overnight.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            samplingTask?.cancel()
            samplingTask = nil
            stopPathMonitoring()
            detailTask?.cancel()
            detailIsQueued = false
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
        lastRateSampleAt = nil
        readRate = 0
        writeRate = 0
        downloadRate = 0
        uploadRate = 0
        cpuReader.reset()
        quickSampler = QuickProcessSampler()
        // The list from before the displays slept describes a different moment.
        processes = []
        processesAreProvisional = false
        hasDetail = false
        engine.resetPending()
        // A sleep gap is not sustained load.
        loadTracker.reset()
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
        if compactMenuBar {
            var presentation = MenuBarPresentation.make(cpu: cpu, gpu: gpu,
                                                        layout: loadTracker.isExpanded ? .expanded : .compact,
                                                        attention: attentionLevel, topInsightID: alerts.first?.id)
            // Compact shows no figures; keep the tooltip's CPU reading current.
            if presentation.layout == .compact { presentation.tooltipKey = Format.percentValue(cpu) }
            return presentation
        }
        var presentation = MenuBarPresentation.make(cpu: cpu, memory: memory?.usedFraction, reading: menuBarReading,
                                                    attention: attentionLevel, topInsightID: alerts.first?.id)
        // The tooltip reads CPU; when the title doesn't, key on CPU so it stays current.
        if menuBarReading != .cpu { presentation.tooltipKey = Format.percentValue(cpu) }
        return presentation
    }

    /// Tooltip and VoiceOver label: what needs attention, or how things are, then the readings.
    var accessibilitySummary: String {
        var parts: [String] = []
        parts.append(alerts.first?.title ?? verdict.text)
        parts.append("CPU \(Format.percentValue(cpu).map(String.init) ?? "unavailable") percent")
        if let gpu, let value = Format.percentValue(gpu) {
            parts.append("GPU \(value) percent")
        }
        if let memory { parts.append("memory pressure \(memory.pressure.label.lowercased())") }
        return "Monitor: " + parts.joined(separator: ", ")
    }

    var thermalLabel: String { Format.thermal(thermalState) }

    enum SnapshotFixture { case typical, worstCase }

    /// Fixed states for `--snapshot-typical` and `--snapshot-fixture`. Diagnostic only; never
    /// sampled over. Worst case is every status that the live Mac rarely shows at once
    /// (critical heat, three alerts, five volumes with long names, a losing charger, no GPU
    /// reading, sleep blockers). Typical is an ordinary working day with nothing wrong.
    func loadSnapshotFixture(_ fixture: SnapshotFixture = .worstCase, alertCount: Int = 0, now: Date = Date()) {
        loadWorstCaseFixture(now: now)
        if fixture == .typical { loadTypicalFixture(alertCount: alertCount) }
    }

    private func loadTypicalFixture(alertCount: Int) {
        gpu = 0.34
        gpuHistory = (0..<Self.historyLength).map { 0.3 + 0.1 * sin(Double($0) / 4) }
        cpu = 0.31
        cpuHistory = (0..<Self.historyLength).map { 0.3 + 0.12 * sin(Double($0) / 5) }
        memory = MemorySnapshot(total: 128 << 30, used: 60_800_000_000, compressed: 1 << 30, cached: 30 << 30,
                                swapUsed: 0, swapTotal: 0, pressure: .normal)
        thermalState = .nominal
        fanSpeeds = [1_390, 1_502]
        battery = BatterySnapshot(percent: 80, isCharging: false, isPluggedIn: true, isFull: false,
                                  minutesRemaining: nil, flowWatts: -5.7, adapterWatts: 100, cycleCount: 157, health: 0.95)
        network.transport = .wifi
        network.displayName = "Wi-Fi"
        downloadRate = 97_000
        uploadRate = 48_000
        downloadHistory = (0..<Self.historyLength).map { $0 % 9 == 0 ? 220_000 : 60_000 }
        uploadHistory = (0..<Self.historyLength).map { $0 % 6 == 0 ? 90_000 : 30_000 }
        volumes = [
            VolumeInfo(id: "/", name: "Macintosh HD", url: URL(filePath: "/"), total: 1_995_000_000_000,
                       available: 605_000_000_000, isInternal: true, freeNow: 13_400_000_000, isReadOnly: true),
            VolumeInfo(id: "/Volumes/Media", name: "Media", url: URL(filePath: "/Volumes/Media"),
                       total: 8_000_000_000_000, available: 2_400_000_000_000, isInternal: false),
        ]
        readRate = 4_100_000
        writeRate = 1_800_000
        processes = [
            ProcessUsage(name: "Adobe Premiere Pro 2026", cpu: 180, memory: 21 << 30, count: 6),
            ProcessUsage(name: "Dia", cpu: 64, memory: 9 << 30, count: 41),
            ProcessUsage(name: "Spotlight indexing", cpu: 41, memory: 1 << 30, count: 5),
            ProcessUsage(name: "WindowServer", cpu: 30, memory: 2 << 30, count: 1),
            ProcessUsage(name: "T3 Code", cpu: 12, memory: 2 << 30, count: 10),
        ]
        insights = Array(alerts.prefix(alertCount)) + notes
    }

    private func loadWorstCaseFixture(now: Date) {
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
        fanMaximums = [5_400, 5_700]
        hasReadFans = true
        battery = BatterySnapshot(percent: 64, isCharging: false, isPluggedIn: true, isFull: false,
                                  minutesRemaining: 121, flowWatts: -30.2, adapterWatts: 100, cycleCount: 157, health: 0.95)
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
            VolumeInfo(id: "/", name: "Macintosh HD", url: URL(filePath: "/"), total: 2_000 * gb, available: 38 * gb, isInternal: true, freeNow: 13 * gb, isReadOnly: true),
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
            ProcessUsage(name: "Photos analysis", cpu: 0.4, memory: 60 << 20, count: 1),
        ]
        insights = [
            Insight(id: "disk|/", severity: .critical, symbol: "externaldrive.badge.exclamationmark",
                    title: "Macintosh HD is almost full", detail: "38 GB available of 2 TB (13 GB free now).", since: now,
                    notifies: true, action: .storageSettings),
            Insight(id: "heat|hot", severity: .warning, symbol: "thermometer.high",
                    title: "Your Mac is hot",
                    detail: "Adobe After Effects 2026 (Beta) Render Engine is using 12 cores.",
                    since: now, notifies: true, action: .activityMonitor,
                    culprit: "Adobe After Effects 2026 (Beta) Render Engine"),
            Insight(id: "charger", severity: .warning, symbol: "powerplug", title: "Battery is draining on the charger",
                    detail: "Down 3% in 12 min on the 100 W charger.", since: now, notifies: true, action: .batterySettings),
            Insight(id: "runaway|Xcode", severity: .info, symbol: "flame", title: "Xcode is busy",
                    detail: "2.4 cores for 12 min.", since: now,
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
        lines.append("STATE \(verdict.text)")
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
            lines.append("DISK  \(volume.name): \(Format.volumeExplanation(volume))")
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
    case cpu, memory, iconOnly
    var id: Self { self }

    var label: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .iconOnly: "Icon only"
        }
    }
}

/// How the status item is laid out. `standard` follows Settings ▸ Menu Bar Shows;
/// the other two belong to the Tweaks compact opt-in.
enum MenuBarLayout: Hashable, Sendable {
    case standard, compact, expanded
}

/// Tweaks (com.erole.Tweaks) owns the compact menu-bar preference; Monitor only reads it.
enum CompactMenuBarPreference {
    nonisolated static let suiteName = "com.erole.Tweaks"
    nonisolated static let key = "menuBarMonitor"
    nonisolated static let changedNotification = Notification.Name("com.erole.Tweaks.menuBarRulesChanged")

    /// Off unless the key is explicitly true; a missing domain leaves current behaviour.
    nonisolated static func isEnabled(in defaults: UserDefaults?) -> Bool {
        defaults?.bool(forKey: key) == true
    }

    /// A fresh suite instance on every read, so a change from Tweaks is never served stale.
    nonisolated static func read() -> Bool {
        isEnabled(in: UserDefaults(suiteName: suiteName))
    }
}

/// Decides when compact mode widens to CPU + GPU. Busy is the higher of CPU and GPU.
/// It expands after busy stays at or above 75% for 15 s and collapses after busy stays
/// below 50% for 30 s; the gap keeps a load hovering near one line from flickering.
struct HeavyLoadTracker: Equatable {
    nonisolated static let expandFraction = 0.75
    nonisolated static let expandAfter: TimeInterval = 15
    nonisolated static let collapseFraction = 0.5
    nonisolated static let collapseAfter: TimeInterval = 30

    private(set) var isExpanded = false
    private var crossingSince: Date?

    mutating func update(cpu: Double, gpu: Double?, now: Date) {
        let busy = max(cpu.isFinite ? cpu : 0, gpu.flatMap { $0.isFinite ? $0 : nil } ?? 0)
        let crossing = isExpanded ? busy < Self.collapseFraction : busy >= Self.expandFraction
        guard crossing else {
            crossingSince = nil
            return
        }
        let since = crossingSince ?? now
        crossingSince = since
        if now.timeIntervalSince(since) >= (isExpanded ? Self.collapseAfter : Self.expandAfter) {
            isExpanded.toggle()
            crossingSince = nil
        }
    }

    mutating func reset() {
        isExpanded = false
        crossingSince = nil
    }
}

struct MenuBarPresentation: Equatable {
    var title: String
    var attention: MenuBarAttention
    var reading: MenuBarReading = .cpu
    var layout: MenuBarLayout = .standard
    /// The top insight's stable id, so the tooltip refreshes when the reason changes
    /// without redrawing for every changing number in its title.
    var topInsightID: String?
    /// Changes when the tooltip's figures change but the title doesn't show them.
    /// Only the tooltip is refreshed then; the title and image stay untouched.
    var tooltipKey: Int?

    static func make(cpu: Double, memory: Double? = nil, reading: MenuBarReading = .cpu,
                     attention: Insight.Severity?, topInsightID: String? = nil) -> MenuBarPresentation {
        let level: MenuBarAttention = switch attention {
        case .critical: .critical
        case .warning: .warning
        default: .none
        }
        let title = switch reading {
        case .cpu: Format.menuBarPercent(cpu)
        case .memory: memory.map(Format.menuBarPercent) ?? Format.menuBarPercent(.nan)
        case .iconOnly: ""
        }
        return MenuBarPresentation(title: title, attention: level, reading: reading, topInsightID: topInsightID)
    }

    /// Compact: the symbol alone. Expanded: "CPU 83% GPU 71%", each figure padded to
    /// the width of "100%". Alerts replace the symbol in both, as in the standard layout.
    static func make(cpu: Double, gpu: Double?, layout: MenuBarLayout,
                     attention: Insight.Severity?, topInsightID: String? = nil) -> MenuBarPresentation {
        var presentation = make(cpu: cpu, reading: .cpu, attention: attention, topInsightID: topInsightID)
        presentation.layout = layout
        switch layout {
        case .standard: break
        case .compact: presentation.title = ""
        case .expanded: presentation.title = expandedTitle(cpu: cpu, gpu: gpu)
        }
        return presentation
    }

    static func expandedTitle(cpu: Double, gpu: Double?) -> String {
        "CPU \(Format.menuBarPercent(cpu)) GPU \(Format.menuBarPercent(gpu ?? .nan))"
    }
}
