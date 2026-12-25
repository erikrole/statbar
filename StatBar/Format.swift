import Foundation

/// Display strings shared by the menu bar, popover, insights and `--report`.
/// Load fractions are 0...1. Process CPU from `ps` is already a percentage.
enum Format {
    static func percent(_ fraction: Double) -> String {
        guard let value = percentValue(fraction) else { return "–" }
        return "\(value)%"
    }

    /// Rounded percentage in 0...100, or nil when the sample is not a real number.
    static func percentValue(_ fraction: Double) -> Int? {
        guard fraction.isFinite else { return nil }
        let clamped = min(max(fraction, 0), 1)
        return Int((clamped * 100).rounded())
    }

    /// Menu bar percentage padded with trailing figure spaces to the width of "100%",
    /// so the symbol beside it never moves as the digit count changes.
    static func menuBarPercent(_ fraction: Double) -> String {
        let text = percent(fraction)
        let digits = text.filter(\.isNumber).count
        return text + String(repeating: "\u{2007}", count: max(0, 3 - max(digits, 1)))
    }

    /// Memory totals for a summary line: "58.6 GB of 128 GB", not "58.63 GB".
    static func gigabytes(_ value: UInt64) -> String {
        let gb = Double(value) / 1_073_741_824
        let digits = gb >= 100 || gb == gb.rounded() ? 0 : 1
        return gb.formatted(.number.precision(.fractionLength(digits))) + " GB"
    }

    /// Process CPU as cores, the unit the insights use: 0.3, 2.4, 12.
    static func processCores(_ cpuPercent: Double) -> String {
        guard cpuPercent.isFinite else { return "–" }
        let cores = max(cpuPercent, 0) / 100
        if cores > 0 && cores < 0.05 { return "<0.1" }
        return cores >= 10 ? posix("%.0f", cores) : posix("%.1f", cores)
    }

    static func bytes(_ value: UInt64) -> String {
        byteCount(Int64(clamping: value), style: .memory)
    }

    /// Drive space at a glance: "605 GB", "2.4 TB", "8.2 GB". Decimal units, like Finder.
    static func capacity(_ value: Int64) -> String {
        let value = Double(max(value, 0))
        // Pick the unit after rounding, so 999.6 GB reads "1 TB" and not "1000 GB".
        for (unit, size) in [("TB", 1e12), ("GB", 1e9), ("MB", 1e6)] where (value / size * 1_000).rounded() >= 1_000 {
            let amount = value / size
            let digits = amount >= 10 ? 0 : 1
            return amount.formatted(.number.precision(.fractionLength(0...digits))) + " " + unit
        }
        return diskBytes(Int64(value))
    }

    /// Shown beside a drive's name when little is free this instant: a big copy may have
    /// to wait while macOS clears purgeable files.
    static func volumeFreeNow(_ volume: VolumeInfo) -> String? {
        purgePending(volume).map { "\(capacity($0)) free now" }
    }

    static func volumeDetail(_ volume: VolumeInfo) -> String {
        "\(capacity(volume.available)) available of \(capacity(volume.total))"
            + (volumeFreeNow(volume).map { " (\($0))" } ?? "")
    }

    /// `volumeDetail` with the reason the two figures differ, for tooltips and the report.
    static func volumeExplanation(_ volume: VolumeInfo) -> String {
        volumeDetail(volume) + (purgePending(volume) == nil ? "" : "; macOS clears the rest as needed")
    }

    private static func purgePending(_ volume: VolumeInfo) -> Int64? {
        guard let now = volume.freeNow, now < 25_000_000_000, volume.available - now >= 10_000_000_000 else { return nil }
        return now
    }

    /// "Adobe After Effects 2026 (Beta) Render Engine" → "After Effects Render Engine".
    static func shortAppName(_ name: String) -> String {
        var words = name.replacingOccurrences(of: "(Beta)", with: " ").split(separator: " ")
        if words.count > 1, words[0] == "Adobe" { words.removeFirst() }
        let kept = words.filter { !($0.count == 4 && $0.hasPrefix("20") && $0.allSatisfy(\.isNumber)) }
        return kept.isEmpty ? name : kept.joined(separator: " ")
    }

    /// Fan effort for a summary line: the busiest fan against its top speed.
    static func fanSummary(speeds: [Double], maximums: [Double]) -> String? {
        guard let fastest = speeds.max() else { return nil }
        if fastest < 1 { return "Fans off" }
        guard speeds.count == maximums.count, maximums.allSatisfy({ $0 > 0 }) else { return "Fans \(rpm(fastest))" }
        return "Fans " + percent(zip(speeds, maximums).map { $0 / $1 }.max() ?? 0)
    }

    static func diskBytes(_ value: Int64) -> String {
        byteCount(max(value, 0), style: .file)
    }

    /// A running byte total held as a Double (session network totals).
    static func transferred(_ bytes: Double) -> String {
        byteCount(clampedByteCount(bytes), style: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        transferred(bytesPerSecond) + "/s"
    }

    /// `ByteCountFormatter` spells zero as "Zero KB", which reads oddly next to numbers
    /// ("Zero KB/s"), so zero gets the same "0 KB" shape as every other value.
    private static func byteCount(_ count: Int64, style: ByteCountFormatter.CountStyle) -> String {
        count == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: count, countStyle: style)
    }

    static func linkSpeed(_ bitsPerSecond: UInt64) -> String {
        if bitsPerSecond >= 1_000_000_000 {
            let gbps = Double(bitsPerSecond) / 1_000_000_000
            let number = abs(gbps.rounded() - gbps) < 0.05 ? posix("%.0f", gbps) : posix("%.1f", gbps)
            return "\(number) Gb/s"
        }
        if bitsPerSecond >= 1_000_000 {
            return "\(bitsPerSecond / 1_000_000) Mb/s"
        }
        if bitsPerSecond >= 1_000 {
            return "\(bitsPerSecond / 1_000) Kb/s"
        }
        return "\(bitsPerSecond) b/s"
    }

    /// Absolute watts for a row that already says whether power is entering or leaving.
    static func watts(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        return "\(posix("%.1f", abs(value))) W"
    }

    /// Signed watts for the text report, where there is no separate direction label.
    static func signedWatts(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        let number = posix("%.1f", abs(value))
        return value < 0 ? "-\(number) W" : "\(number) W"
    }

    static func wholeWatts(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        return "\(posix("%.0f", abs(value))) W"
    }

    static func rpm(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value <= FanReader.maxPlausibleRPM else { return "–" }
        if value < 1 { return "Off" }
        return "\(Int(value.rounded())) rpm"
    }

    static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Cool"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Very hot"
        @unknown default: "Unknown"
        }
    }

    /// `ps` %CPU, which can exceed 100 when an app occupies more than one core.
    static func processPercent(_ cpuPercent: Double) -> String {
        guard cpuPercent.isFinite else { return "–" }
        return "\(posix("%.0f", min(max(cpuPercent, 0), 9_999)))%"
    }

    static func cores(_ cpuPercent: Double) -> String {
        guard cpuPercent.isFinite else { return "–" }
        let cores = max(cpuPercent, 0) / 100
        return cpuPercent >= 1_000 ? posix("%.0f", cores) : posix("%.1f", cores)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "under a minute" }
        let minutesDouble = seconds / 60
        let minutes = minutesDouble >= 1_000_000_000 ? 1_000_000_000 : Int(minutesDouble)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
    }

    private static func clampedByteCount(_ value: Double) -> Int64 {
        guard value.isFinite, value > 0 else { return 0 }
        // Stay under the integer boundary. `Double(Int64.max)` rounds up and
        // `Int64` of that value traps.
        if value >= 9.22e18 { return Int64.max }
        return Int64(value.rounded())
    }

    private static func posix(_ format: String, _ value: Double) -> String {
        String(format: format, locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
