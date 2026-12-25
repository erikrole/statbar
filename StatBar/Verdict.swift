import SwiftUI

/// The line under the app name: how things are, and what is behind it.
struct Verdict: Equatable {
    var text: String
    var symbol: String
    var tone: Tone

    /// Samples averaged for the sentence (about 30 seconds), so it doesn't chase every spike.
    static let window = 15
    static let busyCPU = 0.5
    static let busyGPU = 0.9
    /// An app is named only if it uses this many cores and this share of the load.
    static let namedCores = 2.0
    static let namedShare = 0.25

    static func make(attention: Insight.Severity?, noteCount: Int, thermal: ProcessInfo.ThermalState,
                     cpu: Double, gpu: Double?, coreCount: Int, processes: [ProcessUsage]) -> Verdict {
        let load = load(cpu: cpu, gpu: gpu, coreCount: coreCount, processes: processes)
        func line(_ state: String) -> String { [state, load].compactMap { $0 }.joined(separator: " · ") }
        switch attention {
        case .critical?:
            return Verdict(text: line("Critical"), symbol: "exclamationmark.octagon", tone: .critical)
        case .warning?:
            return Verdict(text: line("Needs attention"), symbol: "exclamationmark.circle", tone: .warning)
        default:
            break
        }
        if thermal != .nominal {
            return Verdict(text: line(Format.thermal(thermal)), symbol: "thermometer.medium", tone: .neutral)
        }
        if let load { return Verdict(text: load, symbol: "gauge.with.dots.needle.67percent", tone: .neutral) }
        if noteCount > 0 {
            return Verdict(text: noteCount == 1 ? "1 note" : "\(noteCount) notes", symbol: "info.circle", tone: .neutral)
        }
        return Verdict(text: "All quiet", symbol: "checkmark.circle", tone: .neutral)
    }

    /// What the Mac is busy with, or nil when it isn't.
    private static func load(cpu: Double, gpu: Double?, coreCount: Int, processes: [ProcessUsage]) -> String? {
        let cpu = cpu.isFinite ? min(max(cpu, 0), 1) : 0
        let busy = cpu * Double(coreCount)
        if busy >= namedCores, let top = processes.max(by: { $0.cpu < $1.cpu }), top.cpu.isFinite {
            let used = min(top.cpu / 100, Double(coreCount))
            if used >= max(namedCores, busy * namedShare) {
                return "\(Format.shortAppName(top.name)) is using \(Int(used.rounded())) of \(coreCount) cores"
            }
        }
        if let gpu, gpu >= busyGPU { return "GPU is fully busy" }
        if cpu >= busyCPU, coreCount > 0 { return "Many apps are busy · \(Int(busy.rounded())) of \(coreCount) cores" }
        return nil
    }
}
