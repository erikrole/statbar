import XCTest
@testable import StatBar

final class ReaderTests: XCTestCase {
    func testSMCStructMatchesKernelLayout() {
        XCTAssertEqual(MemoryLayout<SMCParams>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCParams>.offset(of: \SMCParams.result), 40)
        XCTAssertEqual(MemoryLayout<SMCParams>.offset(of: \SMCParams.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCParams>.offset(of: \SMCParams.bytes), 48)
    }

    func testSMCDecoding() {
        let rpm: Float = 2480
        let bits = rpm.bitPattern
        let bytes = [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)]
        XCTAssertEqual(FanReader.decode(bytes, type: FanReader.fourCharCode("flt ")), 2480)
        XCTAssertEqual(FanReader.decode([0x26, 0xC0], type: FanReader.fourCharCode("fpe2")), 2480)
        XCTAssertEqual(FanReader.decode([2], type: FanReader.fourCharCode("ui8 ")), 2)
    }

    func testCPULoadDeltas() {
        let old = [CPUReader.Ticks(busy: 100, total: 200), CPUReader.Ticks(busy: 50, total: 100)]
        let new = [CPUReader.Ticks(busy: 150, total: 300), CPUReader.Ticks(busy: 50, total: 200)]
        XCTAssertEqual(CPUReader.loads(from: old, to: new), [0.5, 0])
        XCTAssertEqual(CPUReader.loads(from: [], to: new), [])
    }

    func testCPULoadAcrossIndividualCounterWraps() {
        for busy: UInt32 in [0, 1, .max - 1, .max] {
            for idle: UInt32 in [0, 1, .max - 1, .max] {
                for work: UInt32 in [0, 1, 8] {
                    for rest: UInt32 in [0, 1, 8] {
                        let old = CPUReader.Ticks(busy: busy, total: busy &+ idle)
                        let new = CPUReader.Ticks(busy: busy &+ work, total: (busy &+ work) &+ (idle &+ rest))
                        let expected = work + rest == 0 ? 0 : Double(work) / Double(work + rest)
                        XCTAssertEqual(CPUReader.loads(from: [old], to: [new]), [expected])
                    }
                }
            }
        }
    }

    func testCPUResetDiscardsPreSleepBaseline() {
        var reader = CPUReader()
        XCTAssertTrue(reader.sample().isEmpty)
        XCTAssertFalse(reader.sample().isEmpty)
        reader.reset()
        XCTAssertTrue(reader.sample().isEmpty)
    }

    func testProcessParsingFoldsHelpers() {
        let output = """
          101 12.5 102400 Google Chrome
          102 30.0 204800 Google Chrome Helper (Renderer)
          103  5.0  51200 Adobe After Effects 2026
          104  1.0  10240 Browser Helper (Renderer)
        """
        let paths: [Int32: String] = [
            104: "/Applications/Dia.app/Contents/Frameworks/ArcCore.framework/Helpers/Browser Helper (Renderer).app/Contents/MacOS/Browser Helper (Renderer)",
        ]
        let processes = ProcessReader.parse(output, path: { paths[$0] }).sorted { $0.cpu > $1.cpu }
        XCTAssertTrue(processes.contains { $0.name == "Dia" })
        XCTAssertEqual(processes.first?.name, "Google Chrome")
        XCTAssertEqual(processes.first?.cpu, 42.5)
        XCTAssertEqual(processes.first?.count, 2)
        XCTAssertEqual(processes.first?.memory, 300 * 1024 * 1024)
    }

    func testLiveReadersReturnSaneValues() throws {
        let memory = try XCTUnwrap(MemoryReader.read())
        XCTAssertGreaterThan(memory.total, 0)
        XCTAssertLessThanOrEqual(memory.used, memory.total)
        XCTAssertFalse(CPUReader.readGroups().isEmpty)
    }
}

final class PowerTests: XCTestCase {
    func testBatterySnapshotFromRegistry() throws {
        let registry: [String: Any] = [
            "CurrentCapacity": 24, "MaxCapacity": 100, "IsCharging": false, "ExternalConnected": false,
            "FullyCharged": false, "AvgTimeToEmpty": 52, "Voltage": 12_200, "InstantAmperage": NSNumber(value: Int64(-3000)),
            "CycleCount": 72,
            "BatteryData": ["NominalChargeCapacity": 8487, "DesignCapacity": 8579],
        ]
        let battery = try XCTUnwrap(PowerReader.snapshot(from: registry))
        XCTAssertEqual(battery.percent, 24)
        XCTAssertEqual(battery.remainingLabel, "52 min left")
        XCTAssertEqual(battery.flowWatts ?? 0, -36.6, accuracy: 0.01)
        XCTAssertEqual(Format.percent(try XCTUnwrap(battery.health)), "99%")
        XCTAssertNil(battery.adapterWatts)
    }

    func testCalculatingTimeIsHidden() throws {
        let battery = try XCTUnwrap(PowerReader.snapshot(from: [
            "CurrentCapacity": 80, "MaxCapacity": 100, "IsCharging": true, "ExternalConnected": true, "AvgTimeToFull": 65535,
            "AdapterDetails": ["Watts": 140],
        ]))
        XCTAssertNil(battery.remainingLabel)
        XCTAssertEqual(battery.adapterWatts, 140)
        XCTAssertEqual(battery.stateLabel, "Charging")
    }
}

final class HardeningTests: XCTestCase {
    func testCounterRateNeverSpikesOnReset() {
        XCTAssertEqual(counterRate(from: 1_000, to: 3_000, over: 2), 1_000)
        XCTAssertEqual(counterRate(from: 5_000_000, to: 10, over: 2), 0)
        XCTAssertEqual(counterRate(from: 10, to: 20, over: 0), 0)
    }

    func testProcessParsingIgnoresJunkLines() {
        let output = "garbage\n  12 abc 100 Foo\n  13 1.5 2048 Bar Baz\n"
        let processes = ProcessReader.parse(output)
        XCTAssertEqual(processes.map(\.name), ["Bar Baz"])
    }

    func testBatteryWithoutCapacityIsNil() {
        XCTAssertNil(PowerReader.snapshot(from: ["CurrentCapacity": 50]))
        XCTAssertNil(PowerReader.snapshot(from: ["CurrentCapacity": 50, "MaxCapacity": 0]))
    }
}

final class QuickReaderTests: XCTestCase {
    func testCPUTimeRequiresSameProcessLifetime() {
        for ticks: UInt64 in [0, 1, 100, .max] {
            let current = QuickProcessSampler.CPUTime(launch: 2, ticks: ticks)
            for previousTicks: UInt64 in [0, 1, 100, .max] {
                let reused = QuickProcessSampler.CPUTime(launch: 1, ticks: previousTicks)
                XCTAssertEqual(current.percent(since: reused, over: 1), 0)
                let same = QuickProcessSampler.CPUTime(launch: 2, ticks: previousTicks)
                let expected = ticks >= previousTicks ? Double(ticks - previousTicks) * 100 : 0
                XCTAssertEqual(current.percent(since: same, over: 1), expected)
            }
        }
    }

    func testFiniteProcessCPURemainsFiniteAfterGrouping() {
        for count in 1...8 {
            let rows = Array(repeating: "1 1e308 0 App", count: count).joined(separator: "\n")
            XCTAssertEqual(ProcessReader.parse(rows).first?.cpu, count == 1 ? 1e308 : .greatestFiniteMagnitude)
        }
    }

    func testQuickVolumesIncludeStartupDisk() throws {
        let startup = try XCTUnwrap(DiskReader.quickVolumes().first { $0.id == "/" })
        XCTAssertGreaterThan(startup.total, 0)
        XCTAssertGreaterThan(startup.available, 0)
        XCTAssertEqual(DiskReader.quickVolumes().first?.id, "/", "startup disk first")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(DiskReader.importantCapacity(of: startup)), 1)
    }

    func testSamplerRefusesToAverageOverAnInstant() {
        var sampler = QuickProcessSampler()
        XCTAssertNil(sampler.sample(minimumInterval: 60))
        XCTAssertNil(sampler.sample(minimumInterval: 60))
        XCTAssertNotNil(sampler.sample(), "the refused call kept the first baseline")
        XCTAssertTrue(sampler.coveredPIDs.contains(getpid()))
    }

    func testOtherUsersProcessesJoinWithoutDoubleCounting() {
        let mine = [ProcessUsage(name: "Dia", cpu: 50, memory: 100, count: 2)]
        let rows = "10 90.0 1 Dia\n11 5.0 1 Dia\n12 30.0 1 WindowServer"
        let merged = ProcessReader.merge(mine, ProcessReader.parse(rows, excluding: [10])).sorted { $0.name < $1.name }
        XCTAssertEqual(merged, [ProcessUsage(name: "Dia", cpu: 55, memory: 1_124, count: 3),
                                ProcessUsage(name: "WindowServer", cpu: 30, memory: 1_024, count: 1)])
    }

    func testBackgroundJobsGetPlainNames() {
        XCTAssertEqual(ProcessReader.displayName(path: "/usr/libexec/mds_stores", command: "mds_stores"), "Spotlight indexing")
        XCTAssertEqual(ProcessReader.displayName(path: nil, command: "mediaanalysisd"), "Photos analysis")
        XCTAssertEqual(ProcessReader.displayName(path: "/Applications/bird.app/Contents/MacOS/bird", command: "bird"), "bird", "apps keep their own name")
        XCTAssertEqual(ProcessReader.displayName(path: nil, command: "mds2"), "mds2")
        XCTAssertEqual(ProcessReader.displayName(path: "/System/x/com.apple.WebKit.WebContent", command: "com.apple.WebKit.WebContent"), "Web content (all apps)")
    }

    func testQuickProcessSamplerSeesOwnProcesses() throws {
        var sampler = QuickProcessSampler()
        XCTAssertNil(sampler.sample(), "first sample has no CPU baseline, so it publishes nothing")
        var spin = 0.0
        let end = Date().addingTimeInterval(0.3)
        while Date() < end { spin += sin(spin) }
        let second = try XCTUnwrap(sampler.sample())
        XCTAssertFalse(second.isEmpty)
        XCTAssertTrue(second.contains { $0.cpu > 10 }, "the busy test process shows CPU")
        XCTAssertGreaterThan(spin, -1)
    }
}

final class CapacityCacheTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let gb: Int64 = 1_000_000_000

    private func disk(free: Int64, id: String = "/", isReadOnly: Bool = true) -> VolumeInfo {
        VolumeInfo(id: id, name: "Disk", url: URL(filePath: id), total: 2_000 * gb, available: free * gb,
                   isInternal: true, freeNow: free * gb, isReadOnly: isReadOnly)
    }

    func testAsksOnlyWhenOldOrFreeSpaceMoved() {
        var cache = CapacityCache()
        var queries = 0
        func available(free: Int64, at seconds: TimeInterval) -> Int64? {
            cache.apply(to: [disk(free: free)], maxAge: 30, now: start.addingTimeInterval(seconds)) { _ in
                queries += 1
                return 605 * self.gb
            }.first?.available
        }
        XCTAssertEqual(available(free: 13, at: 0), 605 * gb)
        XCTAssertEqual(available(free: 14, at: 29), 605 * gb)
        XCTAssertEqual(queries, 1)
        _ = available(free: 14, at: 31)
        XCTAssertEqual(queries, 2, "old")
        _ = available(free: 20, at: 32)
        XCTAssertEqual(queries, 3, "free space moved more than 5 GB")
        _ = available(free: 20, at: 0)
        XCTAssertEqual(queries, 4, "the clock went back")
    }

    func testMissingAnswersFallBackToTheLastGoodOneThenFreeBlocks() {
        var cache = CapacityCache()
        func available(_ answer: Int64?, at seconds: TimeInterval) -> Int64? {
            cache.apply(to: [disk(free: 13)], maxAge: 1, now: start.addingTimeInterval(seconds)) { _ in answer }.first?.available
        }
        XCTAssertEqual(available(nil, at: 0), 13 * gb)
        XCTAssertEqual(available(0, at: 2), 13 * gb, "some file systems answer 0")
        XCTAssertEqual(available(605 * gb, at: 4), 605 * gb)
        XCTAssertEqual(available(nil, at: 6), 605 * gb)
    }

    func testADriveThatFillsUpWithoutAnAnswerShowsIt() {
        var cache = CapacityCache()
        func available(free: Int64, answer: Int64?, at seconds: TimeInterval) -> Int64? {
            cache.apply(to: [disk(free: free)], maxAge: 30, now: start.addingTimeInterval(seconds)) { _ in answer }.first?.available
        }
        XCTAssertEqual(available(free: 200, answer: 210 * gb, at: 0), 210 * gb)
        XCTAssertEqual(available(free: 100, answer: 0, at: 2), 110 * gb)
        XCTAssertEqual(available(free: 0, answer: nil, at: 4), 10 * gb)
    }

    func testDiskImagesAreNotQueried() {
        var cache = CapacityCache()
        let image = disk(free: 0, id: "/Volumes/Installer")
        XCTAssertEqual(cache.apply(to: [image], maxAge: 30) { _ in XCTFail("queried"); return nil }, [image])
    }
}

final class TunnelOwnershipTests: XCTestCase {
    private typealias Tunnel = SystemNetworkReader.TunnelAddress
    private typealias Service = SystemNetworkReader.NetworkServiceInfo
    private let tailscale = Tunnel(interface: "utun3", ipv4: 0x6449_6352) // 100.73.99.82
    private let campus = Tunnel(interface: "utun6", ipv4: 0x0A01_0203)
    private let tailscaleService = Service(id: "F9A62096", interface: "utun3", name: "Tailscale")

    private func tunnel(_ tunnels: [Tunnel], _ services: [Service]) -> String? {
        SystemNetworkReader.globalProtectTunnel(tunnels: tunnels, services: services)
    }

    func testServicesAreReadFromRealStoreKeys() {
        let services = SystemNetworkReader.tunnelServices(in: [
            "State:/Network/Service/F9A62096/IPv4": ["InterfaceName": "utun3", "Addresses": ["100.73.99.82"]],
            "Setup:/Network/Service/F9A62096": ["UserDefinedName": "Tailscale"],
            "State:/Network/Service/754589DA/IPv4": ["InterfaceName": "en0"],
            "Setup:/Network/Service/754589DA": ["UserDefinedName": "Wi-Fi"],
            "State:/Network/Service/gpd.pan/IPv4": ["InterfaceName": "utun6"],
        ]).sorted { $0.interface < $1.interface }
        XCTAssertEqual(services, [tailscaleService, Service(id: "gpd.pan", interface: "utun6")])
    }

    func testTailscaleIsNotGlobalProtect() {
        XCTAssertNil(tunnel([tailscale], [tailscaleService]))
        XCTAssertNil(tunnel([tailscale], []), "by address, if its service is missing")
        XCTAssertNil(tunnel([campus], [Service(id: "x", interface: "utun6", name: "WireGuard")]))
    }

    func testGlobalProtectIsFoundBesideTailscale() {
        XCTAssertEqual(tunnel([tailscale, campus], [tailscaleService]), "utun6")
        XCTAssertEqual(tunnel([tailscale, campus], [tailscaleService, Service(id: "gpd.pan", interface: "utun6")]), "utun6")
        XCTAssertEqual(tunnel([tailscale], [Service(id: "gpd.pan", interface: "utun3")]), "utun3", "its own service beats the address")
        XCTAssertEqual(tunnel([campus], [Service(id: "y", interface: "utun6", name: "GlobalProtect VPN")]), "utun6")
    }
}

final class VolumeKindTests: XCTestCase {
    func testACardInTheBuiltInSlotIsNotABuiltInDrive() {
        XCTAssertFalse(DiskReader.isBuiltIn("/Volumes/CARD", isInternal: true, canComeOut: true))
        XCTAssertTrue(DiskReader.isBuiltIn("/Volumes/Data", isInternal: true, canComeOut: false))
        XCTAssertFalse(DiskReader.isBuiltIn("/Volumes/Media", isInternal: false, canComeOut: false))
        XCTAssertFalse(DiskReader.isBuiltIn("/Volumes/Media", isInternal: nil, canComeOut: false))
        XCTAssertTrue(DiskReader.isBuiltIn("/", isInternal: nil, canComeOut: false))
        XCTAssertEqual(DiskReader.quickVolumes().first?.isInternal, true, "this Mac's own startup disk")
    }
}
