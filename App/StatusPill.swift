import Accessibility
import SwiftUI

/// One line saying which location the phone is reporting right now.
struct StatusPill: View {
    @EnvironmentObject private var sim: Simulator

    init() {}

    var body: some View {
        HStack(spacing: 7) {
            symbol
            Text(text)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .surface(Capsule())
        .animation(.snappy, value: text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status")
        .accessibilityValue(text)
        .onChange(of: text) { _, new in
            AccessibilityNotification.Announcement(new).post()
        }
    }

    @ViewBuilder
    private var symbol: some View {
        switch sim.status {
        case .idle:
            Image(systemName: "location.fill").font(.caption).foregroundStyle(.secondary)
        case .active where sim.isConfirmed:
            Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(Theme.good)
        case .active:
            Image(systemName: "clock").font(.footnote).foregroundStyle(Theme.busy)
        case .reconnecting:
            Image(systemName: "wifi.exclamationmark").font(.footnote).foregroundStyle(Theme.busy)
        case .working, .stopping:
            ProgressView().controlSize(.mini)
        }
    }

    private var text: String {
        switch sim.status {
        case .idle: return "Real location"
        case .working(let stage): return stage
        case .active: return sim.isConfirmed ? "Simulating, confirmed by iOS" : "Simulating, waiting for iOS…"
        case .reconnecting: return "Reconnecting…"
        case .stopping: return "Restoring real location…"
        }
    }
}
