import AppKit
import SwiftUI

/// Problems that need a look, above the readings. The most serious one explains itself; the
/// rest take a line each, so several at once still leave the readings on screen.
struct AlertsView: View {
    let alerts: [Insight]

    var body: some View {
        let apps = alerts.contains { $0.culprit != nil } ? RunningApps.byName() : [:]
        VStack(spacing: 0) {
            ForEach(Array(alerts.enumerated()), id: \.element.id) { index, alert in
                AlertRow(alert: alert, showsDetail: index == 0,
                         app: alert.culprit.flatMap { apps[$0] })
                    .transition(.opacity)
            }
        }
    }
}

private struct AlertRow: View {
    let alert: Insight
    let showsDetail: Bool
    let app: NSRunningApplication?

    var body: some View {
        let tone = Tone(alert.severity)
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: alert.symbol)
                .foregroundStyle(tone.fill)
                .symbolRenderingMode(.monochrome)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(showsDetail ? .subheadline.weight(.semibold) : .caption.weight(.medium))
                    .lineLimit(showsDetail ? 2 : 1)
                if showsDetail, let detail = alert.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel([alert.severity == .critical ? "Critical" : "Warning", alert.title, alert.detail]
                .compactMap { $0 }.joined(separator: ". "))
            Spacer(minLength: 0)
            if let app, let name = alert.culprit {
                // The detail names the app; a long name here would squeeze it out.
                Button("Show App") { app.activate() }
                    .alertButton()
                    .help("Show \(name)")
                    .accessibilityLabel("Show \(name)")
            } else if let action = alert.action {
                Button(action.buttonTitle) { NSWorkspace.shared.open(action.url) }
                    .alertButton()
                    .help(action.title)
            }
        }
        .help(alert.detail ?? alert.title)
        .padding(.horizontal, 16)
        .padding(.vertical, showsDetail ? 8 : 4)
        .background(tone.fill.opacity(alert.severity == .critical ? 0.12 : 0.10))
    }
}

private extension View {
    /// Drawn in SwiftUI so `--snapshot` shows it too.
    func alertButton() -> some View {
        buttonStyle(AlertButtonStyle()).fixedSize()
    }
}

private struct AlertButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(configuration.isPressed ? 0.20 : 0.10), in: Capsule())
            .contentShape(Capsule())
    }
}

/// A note or a past event, in the disclosure below the readings.
struct NoteRow: View {
    let insight: Insight
    var showsTime = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: insight.symbol)
                .foregroundStyle(Tone(insight.severity).fill)
                .symbolRenderingMode(.monochrome)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(insight.title).foregroundStyle(.primary)
                if let detail = insight.detail { Text(detail) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if showsTime {
                Text(insight.since.formatted(date: .omitted, time: .shortened))
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
