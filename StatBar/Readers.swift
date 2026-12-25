import Darwin
import Foundation
import IOKit

// Every reader here uses public, unprivileged interfaces: Mach host statistics,
// sysctl, the IORegistry and FileManager. Nothing needs admin rights.

// MARK: - CPU

/// Per-core load from `host_processor_info`, grouped into the chip's core types.
struct CPUReader {
    struct Ticks: Equatable {
        var busy: UInt32
        var total: UInt32
    }

    struct CoreGroup: Equatable, Sendable {
        let name: String
        let coreCount: Int
    }

    /// Core groups in CPU-index order. Apple silicon numbers its lowest performance
    /// level first, so the last `hw.perflevel` comes first.
    let groups: [CoreGroup]
    private var previous: [Ticks] = []

    init() {
        groups = Self.readGroups()
    }

    static func readGroups() -> [CoreGroup] {
        let levels = sysctlInt("hw.nperflevels") ?? 1
        var groups: [CoreGroup] = []
        for level in stride(from: levels - 1, through: 0, by: -1) {
            let count = sysctlInt("hw.perflevel\(level).logicalcpu") ?? 0
            let name = sysctlString("hw.perflevel\(level).name") ?? "Level \(level)"
            if count > 0 { groups.append(CoreGroup(name: name, coreCount: count)) }
        }
        // Intel Macs have no perflevel sysctls; show every core as one group.
        if groups.isEmpty, let cores = sysctlInt("hw.logicalcpu"), cores > 0 {
            groups = [CoreGroup(name: "Cores", coreCount: cores)]
        }
        return groups
    }

    /// Load of each core since the previous call, 0...1. Empty on the first call.
    mutating func sample() -> [Double] {
        let current = Self.readTicks()
        defer { previous = current }
        return Self.loads(from: previous, to: current)
    }

    mutating func reset() {
        previous = []
    }

    static func loads(from old: [Ticks], to new: [Ticks]) -> [Double] {
        guard old.count == new.count else { return [] }
        return zip(old, new).map { old, new in
            let total = new.total &- old.total
            guard total > 0 else { return 0 }
            return min(1, Double(new.busy &- old.busy) / Double(total))
        }
    }

    private static func readTicks() -> [Ticks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        return (0..<Int(count)).map { core in
            let base = core * Int(CPU_STATE_MAX)
            let user = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            let idle = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            // Mach publishes 32-bit counters. Sum and subtract in the same ring
            // so a wrap in any individual counter preserves the interval delta.
            let busy = user &+ system &+ nice
            return Ticks(busy: busy, total: busy &+ idle)
        }
    }
}

// MARK: - GPU

/// GPU load from the accelerator's own `PerformanceStatistics` in the IORegistry.
enum GPUReader {
    static func utilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
            else { continue }
            guard let fraction = Self.fraction(fromDevicePercent: percent) else { continue }
            best = max(best ?? 0, fraction)
        }
        return best
    }

    /// Device utilization is reported as a percentage. Non-finite or out-of-range
    /// samples must not reach the menu bar, where `Int` conversion would trap.
    static func fraction(fromDevicePercent percent: Double) -> Double? {
        guard percent.isFinite else { return nil }
        return min(max(percent / 100, 0), 1)
    }
}

// MARK: - Memory

struct MemorySnapshot: Equatable, Sendable {
    enum Pressure: Int, Sendable {
        case normal = 1, warning = 2, critical = 4

        var label: String {
            switch self {
            case .normal: "Normal"
            case .warning: "Elevated"
            case .critical: "Critical"
            }
        }
    }

    let total: UInt64
    /// What Activity Monitor calls Memory Used: app memory + wired + compressed.
    let used: UInt64
    let compressed: UInt64
    let cached: UInt64
    let swapUsed: UInt64
    let swapTotal: UInt64
    let pressure: Pressure

    var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(used) / Double(total), 0), 1)
    }

    /// `kern.memorystatus_vm_pressure_level` is 1, 2 or 4. Anything in between still
    /// means the machine is no longer idle.
    static func pressure(forLevel level: Int) -> Pressure {
        if let known = Pressure(rawValue: level) { return known }
        if level >= 4 { return .critical }
        if level >= 2 { return .warning }
        return .normal
    }
}

enum MemoryReader {
    static func read() -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(sysctlInt64("hw.pagesize") ?? 16_384)
        // Clamped: purgeable pages can briefly outnumber internal ones, and a plain
        // UInt64 subtraction would trap.
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = internalPages > purgeable ? internalPages - purgeable : 0
        let wired = UInt64(stats.wire_count)
        let compressed = UInt64(stats.compressor_page_count)
        let cached = UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        let level = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        return MemorySnapshot(
            total: UInt64(sysctlInt64("hw.memsize") ?? 0),
            used: (app + wired + compressed) * page,
            compressed: compressed * page,
            cached: cached * page,
            swapUsed: swap.xsu_used,
            swapTotal: swap.xsu_total,
            pressure: MemorySnapshot.pressure(forLevel: level)
        )
    }
}

// MARK: - Disks

struct VolumeInfo: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
    let total: Int64
    /// What macOS will make available for something you want to keep: free space plus
    /// purgeable files it clears on demand. The figure Finder shows and alerts judge.
    var available: Int64
    /// Built in for good. A card in the Mac's own SD slot doesn't count.
    let isInternal: Bool
    /// Blocks free this instant, before macOS purges anything.
    var freeNow: Int64? = nil
    var isReadOnly = false

    var usedFraction: Double {
        guard total > 0 else { return 0 }
        let fraction = 1 - Double(available) / Double(total)
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }
}

enum DiskReader {
    /// Local, browsable volumes straight from the kernel's mount table (well under a
    /// millisecond): the startup disk first, then the rest by name. Network shares are left
    /// out because asking them for space can stall. `available` starts as the kernel's free
    /// blocks, which can be hundreds of gigabytes short on APFS; `CapacityCache` corrects it.
    static func quickVolumes() -> [VolumeInfo] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { return [] }
        var result: [VolumeInfo] = []
        for index in 0..<Int(count) {
            var entry = mounts[index]
            let flags = UInt32(entry.f_flags)
            guard flags & UInt32(MNT_LOCAL) != 0, flags & UInt32(MNT_DONTBROWSE) == 0 else { continue }
            let path = withUnsafePointer(to: &entry.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard path == "/" || (path.hasPrefix("/Volumes/") && path.split(separator: "/").count == 2) else { continue }
            let blockSize = Int64(entry.f_bsize)
            let fsid = "\(entry.f_fsid.val.0):\(entry.f_fsid.val.1)"
            let identity = volumeIdentity(path, fsid: fsid)
            result.append(VolumeInfo(
                id: path,
                name: identity.name,
                url: URL(filePath: path),
                total: Int64(entry.f_blocks) * blockSize,
                available: Int64(entry.f_bavail) * blockSize,
                isInternal: identity.isInternal,
                freeNow: Int64(entry.f_bavail) * blockSize,
                isReadOnly: flags & UInt32(MNT_RDONLY) != 0
            ))
        }
        return result.sorted { lhs, rhs in
            if (lhs.id == "/") != (rhs.id == "/") { return lhs.id == "/" }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Space macOS would make available for important files. A fresh URL each time, because
    /// URL caches resource values. Takes 3 to 25 ms per volume, so callers go through `CapacityCache`.
    static func importantCapacity(of volume: VolumeInfo) -> Int64? {
        let url = URL(filePath: volume.id)
        return try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    // NSCache is documented as thread-safe; it's read from the background detail task.
    nonisolated(unsafe) private static let identityCache = NSCache<NSString, VolumeIdentity>()

    /// The volume's real (possibly renamed or localized) name and whether it's internal,
    /// looked up once per mount path and filesystem ID so remounting a different drive at the same path refreshes it.
    static func volumeIdentity(_ path: String, fsid: String = "") -> (name: String, isInternal: Bool) {
        let key = "\(path)|\(fsid)" as NSString
        if let cached = identityCache.object(forKey: key) { return (cached.name, cached.isInternal) }
        let values = try? URL(filePath: path).resourceValues(forKeys: [
            .volumeNameKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
        ])
        let identity = VolumeIdentity(
            name: values?.volumeName ?? URL(filePath: path).lastPathComponent,
            isInternal: isBuiltIn(path, isInternal: values?.volumeIsInternal,
                                  canComeOut: values?.volumeIsRemovable == true || values?.volumeIsEjectable == true)
        )
        identityCache.setObject(identity, forKey: key)
        return (identity.name, identity.isInternal)
    }

    /// macOS calls the built-in SD slot internal, so ask whether the media can come out too.
    static func isBuiltIn(_ path: String, isInternal: Bool?, canComeOut: Bool) -> Bool {
        path == "/" ? isInternal ?? true : isInternal == true && !canComeOut
    }

    private final class VolumeIdentity: NSObject {
        let name: String
        let isInternal: Bool
        init(name: String, isInternal: Bool) {
            self.name = name
            self.isInternal = isInternal
        }
    }

    /// Total bytes read and written by every block device since boot.
    static func ioTotals() -> (read: UInt64, write: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0
        var write: UInt64 = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, write)
    }
}

/// Turns the kernel's free blocks into the space that is really available, asking macOS
/// only when the last answer is old or free space has moved a lot since.
struct CapacityCache: Sendable {
    /// Free blocks moving this far means a big copy, render or purge: ask again.
    static let staleAfterChange: Int64 = 5_000_000_000

    private struct Entry: Sendable {
        /// Last good answer, nil if macOS has never given one for this volume.
        var available: Int64?
        var freeWhenRead: Int64
        var readAt: Date
    }
    private var entries: [String: Entry] = [:]

    mutating func apply(to volumes: [VolumeInfo], maxAge: TimeInterval, now: Date = Date(),
                        query: (VolumeInfo) -> Int64? = DiskReader.importantCapacity) -> [VolumeInfo] {
        var kept: [String: Entry] = [:]
        let result = volumes.map { volume -> VolumeInfo in
            // A mounted disk image has nothing to purge. The startup volume is a sealed,
            // read-only snapshot but shares its space with the writable data volume.
            if volume.isReadOnly && volume.id != "/" { return volume }
            let free = volume.freeNow ?? volume.available
            // Total is part of the key so another drive at the same path starts over.
            let key = "\(volume.id)|\(volume.total)"
            var entry = entries[key]
            let age = entry.map { now.timeIntervalSince($0.readAt) }
            let isCurrent = entry.map { abs($0.freeWhenRead - free) <= Self.staleAfterChange } == true
                && age.map { $0 >= 0 && $0 < maxAge } == true
            if !isCurrent {
                // Some file systems answer 0 or nothing. Keep the last good answer, less
                // whatever has been written since, so a drive filling up still shows it.
                let answer = query(volume).flatMap { $0 > 0 ? $0 : nil }
                let carried = entry.flatMap { last in
                    last.available.map { $0 - max(last.freeWhenRead - free, 0) }
                }
                entry = Entry(available: answer ?? carried, freeWhenRead: free, readAt: now)
            }
            kept[key] = entry
            var volume = volume
            volume.available = min(max(entry?.available ?? free, free), max(volume.total, free))
            return volume
        }
        entries = kept
        return result
    }
}

// MARK: - Fans

/// Reads fan speeds from the System Management Controller. Reading is allowed
/// without privileges; StatBar never writes to the SMC.
final class FanReader {
    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// Above this, the SMC returned garbage. `Int(rpm)` in the popover would trap.
    static let maxPlausibleRPM = 12_000.0

    static func fanCount(_ value: Double) -> Int? {
        guard value.isFinite, value >= 1, value <= 4 else { return nil }
        return Int(value)
    }

    static func plausibleRPM(_ value: Double) -> Double? {
        guard value.isFinite, value >= 0, value <= maxPlausibleRPM else { return nil }
        return value
    }

    /// Current speed of each fan in RPM; empty on Macs without fans.
    func speeds() -> [Double] {
        guard let count = readValue("FNum").flatMap(Self.fanCount) else { return [] }
        return (0..<count).compactMap { readValue("F\($0)Ac").flatMap(Self.plausibleRPM) }
    }

    /// Top speed of each fan in RPM. Fixed per Mac, so read it once.
    func maximums() -> [Double] {
        guard let count = readValue("FNum").flatMap(Self.fanCount) else { return [] }
        return (0..<count).compactMap { readValue("F\($0)Mx").flatMap(Self.plausibleRPM) }
    }

    private func readValue(_ key: String) -> Double? {
        var input = SMCParams()
        input.key = Self.fourCharCode(key)
        input.data8 = 9 // read key info
        var info = SMCParams()
        guard call(&input, &info) else { return nil }

        input.keyInfo.dataSize = info.keyInfo.dataSize
        input.data8 = 5 // read bytes
        var output = SMCParams()
        guard call(&input, &output) else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.keyInfo.dataSize))) }
        return Self.decode(bytes, type: info.keyInfo.dataType)
    }

    private func call(_ input: inout SMCParams, _ output: inout SMCParams) -> Bool {
        var outputSize = MemoryLayout<SMCParams>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<SMCParams>.stride, &output, &outputSize)
        return result == KERN_SUCCESS && output.result == 0
    }

    static func decode(_ bytes: [UInt8], type: UInt32) -> Double? {
        switch type {
        case fourCharCode("flt "):
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            // Garbage bytes can decode to NaN or infinity, which would trap in Int(rpm).
            return value.isFinite && value >= 0 ? value : nil
        case fourCharCode("fpe2"):
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case fourCharCode("ui8 "):
            return bytes.first.map(Double.init)
        case fourCharCode("ui16"):
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return nil
        }
    }

    static func fourCharCode(_ string: String) -> UInt32 {
        string.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Mirrors the SMC kernel extension's `SMCKeyData_t` (80 bytes).
struct SMCParams {
    struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, memory: UInt32 = 0 }
    // Explicit padding: Swift would otherwise pack `result` into KeyInfo's tail padding,
    // which C does not, and the kernel would read the wrong command byte.
    struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var padding: (UInt8, UInt8, UInt8) = (0, 0, 0) }

    var key: UInt32 = 0
    var version = Version()
    var pLimit = PLimit()
    var keyInfo = KeyInfo()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
}

// MARK: - Processes

struct ProcessUsage: Identifiable, Equatable, Sendable {
    let name: String
    let cpu: Double
    let memory: UInt64
    let count: Int

    var id: String { name }
}

/// Per-process CPU and memory straight from the kernel via libproc: about 7 ms for every
/// process you own, against ~55 ms to launch `ps`. Processes owned by other users
/// (WindowServer, root daemons) aren't visible this way; while the popover is open
/// `ProcessReader` fills in just those, so opening it never changes an app's numbers.
struct QuickProcessSampler: Sendable {
    struct CPUTime {
        let launch: UInt64
        let ticks: UInt64

        func percent(since previous: CPUTime?, over elapsed: UInt64) -> Double {
            guard let previous, launch == previous.launch, ticks >= previous.ticks, elapsed > 0 else { return 0 }
            return Double(ticks - previous.ticks) / Double(elapsed) * 100
        }
    }

    private var previous: [pid_t: CPUTime] = [:]
    private var namesByPath: [String: String] = [:]
    private var previousAt: UInt64 = 0
    /// Processes the last call could read, so `ps` can supply only the others.
    private(set) var coveredPIDs: Set<pid_t> = []

    /// Below this the average is mostly noise.
    static let minimumInterval: TimeInterval = 1

    private static func seconds(_ ticks: UInt64) -> TimeInterval {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else { return 0 }
        return Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    /// CPU is the average since the previous call. The first call only records the baseline
    /// and returns nil: publishing it would list every app at 0% CPU until the next sample.
    /// A call sooner than `minimumInterval` also returns nil and leaves the baseline alone.
    mutating func sample(minimumInterval: TimeInterval = 0) -> [ProcessUsage]? {
        if previousAt != 0, Self.seconds(mach_absolute_time() - previousAt) < minimumInterval { return nil }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = mach_absolute_time()
        let elapsedTicks = previousAt == 0 ? 0 : now - previousAt
        var current: [pid_t: CPUTime] = [:]
        var groups: [String: (cpu: Double, memory: UInt64, count: Int)] = [:]

        var activeNames: [String: String] = [:]
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { continue }
            // rusage CPU times use the same units as mach_absolute_time (Mach ticks on
            // Apple silicon, nanoseconds on Intel), so their ratio needs no conversion.
            let cpuTime = CPUTime(launch: info.ri_proc_start_abstime, ticks: info.ri_user_time + info.ri_system_time)
            current[pid] = cpuTime
            guard elapsedTicks > 0 else { continue }
            let cpu = cpuTime.percent(since: previous[pid], over: elapsedTicks)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let full = String(cCharacters: path)
            // Key by the observed path so exec and PID reuse immediately pick up the new name.
            let name = namesByPath[full] ?? ProcessReader.displayName(path: full, command: URL(filePath: full).lastPathComponent)
            activeNames[full] = name
            var entry = groups[name] ?? (0, 0, 0)
            entry.cpu += cpu
            entry.memory += info.ri_phys_footprint
            entry.count += 1
            groups[name] = entry
        }
        namesByPath = activeNames
        previous = current
        coveredPIDs = Set(current.keys)
        previousAt = now
        guard elapsedTicks > 0 else { return nil }
        return groups.map { ProcessUsage(name: $0.key, cpu: $0.value.cpu, memory: $0.value.memory, count: $0.value.count) }
    }
}

/// Top apps by CPU and memory from `ps`. Helper processes are folded into the app
/// whose bundle they live in, so Chrome's or Dia's dozens of helpers count as one app.
enum ProcessReader {
    static func sample(excluding covered: Set<pid_t> = []) -> [ProcessUsage] {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm="]
        // ps formats %CPU with the locale's decimal separator; force "12.5", not "12,5".
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self), excluding: covered, path: executablePath)
    }

    static func parse(_ output: String, excluding covered: Set<pid_t> = [], path: (Int32) -> String? = { _ in nil }) -> [ProcessUsage] {
        var groups: [String: (cpu: Double, memory: UInt64, count: Int)] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), !covered.contains(pid),
                  let cpu = Double(parts[1]), cpu.isFinite, cpu >= 0,
                  let rssKB = UInt64(parts[2]) else { continue }
            let name = displayName(path: path(pid), command: String(parts[3]))
            let bytes = rssKB > UInt64.max / 1024 ? UInt64.max : rssKB * 1024
            var entry = groups[name] ?? (0, 0, 0)
            entry.cpu = min(Double.greatestFiniteMagnitude, entry.cpu + cpu)
            entry.memory = entry.memory > UInt64.max - bytes ? UInt64.max : entry.memory + bytes
            entry.count += 1
            groups[name] = entry
        }
        return groups.map { ProcessUsage(name: $0.key, cpu: $0.value.cpu, memory: $0.value.memory, count: $0.value.count) }
    }

    /// Adds two lists that cover different processes, joining rows that share a name.
    static func merge(_ lhs: [ProcessUsage], _ rhs: [ProcessUsage]) -> [ProcessUsage] {
        var groups = Dictionary(lhs.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for other in rhs {
            guard let mine = groups[other.name] else { groups[other.name] = other; continue }
            let (memory, overflow) = mine.memory.addingReportingOverflow(other.memory)
            groups[other.name] = ProcessUsage(name: other.name, cpu: mine.cpu + other.cpu,
                                              memory: overflow ? .max : memory, count: mine.count + other.count)
        }
        return Array(groups.values)
    }

    /// The app a process belongs to, else a plain name for macOS's own background work.
    static func displayName(path: String?, command: String) -> String {
        if let app = path.flatMap(outermostAppName) { return app }
        let name = appName(command)
        return backgroundJobs[name] ?? name
    }

    /// Exact process names only, so nothing else is ever relabelled.
    private static let backgroundJobs: [String: String] = [
        "mds": spotlight, "mds_stores": spotlight, "mdworker": spotlight, "mdworker_shared": spotlight,
        "spotlightknowledged": spotlight, "corespotlightd": spotlight,
        "mediaanalysisd": "Photos analysis", "photoanalysisd": "Photos analysis",
        "backupd": timeMachine,
        "cloudd": "Cloud sync", "bird": "Cloud sync", "fileproviderd": "Cloud sync",
        "VTDecoderXPCService": "Video decode/encode", "VTEncoderXPCService": "Video decode/encode",
    ]
    static let spotlight = "Spotlight indexing"
    static let timeMachine = "Time Machine"

    /// "/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app/…" → "Google Chrome".
    static func outermostAppName(_ path: String) -> String? {
        guard let component = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) else { return nil }
        return String(component.dropLast(4))
    }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cCharacters: buffer)
    }

    static func appName(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        if let range = trimmed.range(of: " Helper") { return String(trimmed[..<range.lowerBound]) }
        if trimmed.hasSuffix("WebContent") || trimmed.hasSuffix("Networking") || trimmed.hasSuffix("GPU"),
           trimmed.hasPrefix("com.apple.WebKit") { return "Web content (all apps)" }
        return trimmed
    }
}

// MARK: - Rates

/// Bytes per second between two cumulative counters. Counters that went backwards
/// (a drive was ejected, an interface reset) read as zero rather than a huge spike.
func counterRate(from old: UInt64, to new: UInt64, over seconds: TimeInterval) -> Double {
    guard new >= old, seconds > 0 else { return 0 }
    return Double(new - old) / seconds
}

// MARK: - sysctl helpers

func sysctlInt(_ name: String) -> Int? {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return Int(value)
}

func sysctlInt64(_ name: String) -> Int64? {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return value
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    return String(cCharacters: buffer)
}

extension String {
    /// Decodes a NUL-terminated C character buffer.
    init(cCharacters buffer: [CChar]) {
        self = buffer.withUnsafeBytes { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
