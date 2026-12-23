import ActivityKit
import AppIntents
import SwiftUI

/// A colour that can be stored and passed to the Lock Screen.
struct RGB: Codable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }

    /// Relative luminance, 0 (black) to 1 (white).
    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static let white = RGB(1, 1, 1)
    static let black = RGB(0, 0, 0)

    /// Darkened until white text can be read on it.
    func darkened(to limit: Double) -> RGB {
        var color = self
        while color.luminance > limit { color = color.mixed(with: .black, 0.06) }
        return color
    }

    /// Lightened until it stands out on a dark background.
    func lightened(to limit: Double) -> RGB {
        var color = self
        while color.luminance < limit { color = color.mixed(with: .white, 0.06) }
        return color
    }
}

/// What the Lock Screen and Dynamic Island show while Drift is simulating.
struct DriftActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case moving, paused, waiting, arrived, holding, reconnecting
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        /// "Walking to Trafalgar Square"
        var title: String
        /// "1.2 km left"
        var detail: String
        var icon: String
        /// 0...1 along the route. Nil without a route.
        var progress: Double?
        /// While moving or waiting, iOS counts these down by itself between updates.
        var began: Date
        var ends: Date?
        var accent: RGB
    }
}

/// The app sets this. The buttons run inside the app, not in the widget.
@MainActor
enum DriftRemote {
    static var perform: ((String) -> Void)?
}

struct DriftControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Control Drift"
    static var isDiscoverable = false

    @Parameter(title: "Action") var action: String

    init() {}
    init(_ action: String) { self.action = action }

    func perform() async throws -> some IntentResult {
        let wasRunning = await MainActor.run { () -> Bool in
            DriftRemote.perform?(action)
            return DriftRemote.perform != nil
        }
        // The app was closed, so nothing is being simulated any more.
        if !wasRunning {
            for activity in Activity<DriftActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        return .result()
    }
}

/// The Lock Screen card. Also drawn inside the app for the build's screenshots.
struct LockScreenCard: View {
    let state: DriftActivityAttributes.ContentState
    var isStale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: state.icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(DriftActivityStyle.onAccent(state))
                    .frame(width: 40, height: 40)
                    .background(state.accent.color, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.headline).lineLimit(1)
                    DriftActivityStyle.detail(state, isStale: isStale)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if state.progress != nil { DriftActivityStyle.bar(state) }
            DriftActivityButtons(state: state)
        }
        .padding(16)
    }
}

struct DriftActivityButtons: View {
    let state: DriftActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            switch state.phase {
            case .moving: button("Pause", "pause.fill", "pause")
            case .paused: button("Resume", "play.fill", "resume")
            case .waiting: button("Go now", "forward.fill", "skip")
            case .arrived: button("Run it back", "arrow.uturn.backward", "resume")
            case .holding, .reconnecting: EmptyView()
            }
            Button(intent: DriftControlIntent("stop")) {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 28)
            }
            .tint(.red)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private func button(_ title: String, _ icon: String, _ action: String) -> some View {
        Button(intent: DriftControlIntent(action)) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 28)
        }
        .tint(state.accent.color)
    }
}

enum DriftActivityStyle {
    static func onAccent(_ state: DriftActivityAttributes.ContentState) -> Color {
        state.accent.luminance > 0.3 ? .black : .white
    }

    /// The date range iOS animates by itself, when there is one that lies ahead.
    private static func range(_ state: DriftActivityAttributes.ContentState) -> ClosedRange<Date>? {
        guard let ends = state.ends, ends > state.began, state.phase == .moving || state.phase == .waiting else { return nil }
        return state.began...ends
    }

    @ViewBuilder
    static func detail(_ state: DriftActivityAttributes.ContentState, isStale: Bool) -> some View {
        if isStale {
            Text("Open Drift to check on it")
        } else if state.phase == .waiting, let range = range(state) {
            Text("Leaves in \(Text(timerInterval: range, countsDown: true))").monospacedDigit()
        } else {
            Text(state.detail)
        }
    }

    @ViewBuilder
    static func bar(_ state: DriftActivityAttributes.ContentState) -> some View {
        if state.phase == .moving, let range = range(state) {
            ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(state.accent.color)
        } else {
            ProgressView(value: min(1, max(0, state.progress ?? 0))).tint(state.accent.color)
        }
    }
}
