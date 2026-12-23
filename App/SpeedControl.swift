import SwiftUI

/// Pace buttons plus the exact speed. Tapping the speed opens a slider for fine changes.
struct SpeedControl: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @AppStorage("units") private var units = Units.system
    @AppStorage("fineSpeed") private var showsFine = false

    private static let slowest = 1.0
    private static let fastest = 130.0

    init() {}

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                paces
                speedButton
            }
            if showsFine { fineControl }
        }
    }

    private var paces: some View {
        ControlChoiceBar(items: Pace.allCases, selected: sim.pace, select: { choose($0) }) { pace in
            Image(systemName: pace.icon).accessibilityLabel(pace.rawValue.capitalized)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pace")
    }

    /// Choosing the current pace again puts its usual speed back.
    private func choose(_ pace: Pace) {
        Haptics.tap()
        withAnimation(.snappy) {
            sim.pace = pace
            sim.speed = pace.speed
        }
    }

    private var speedButton: some View {
        Button {
            withAnimation(.snappy) { showsFine.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(units.speed(sim.speed))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: showsFine ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minWidth: 100, minHeight: 44)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speed, \(units.speed(sim.speed))")
        .accessibilityHint(showsFine ? "Hides the speed slider" : "Shows the speed slider")
    }

    // MARK: Fine speed

    private var fineControl: some View {
        HStack(spacing: 4) {
            stepButton("minus", up: false)
            Slider(value: sliderPosition, in: 0...1).tint(palette.accent)
            stepButton("plus", up: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed")
        .accessibilityValue(units.speed(sim.speed))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(up: true)
            case .decrement: step(up: false)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ icon: String, up: Bool) -> some View {
        Button { step(up: up) } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
    }

    /// Logarithmic, so walking speeds get as much of the track as driving speeds.
    private var sliderPosition: Binding<Double> {
        Binding(
            get: { min(1, max(0, log(max(Self.slowest, sim.speed)) / log(Self.fastest))) },
            set: { position in
                let value = units.speedValue(pow(Self.fastest, position))
                let size = value < 20 ? 0.1 : 1.0
                apply((value / size).rounded() * size)
            }
        )
    }

    /// Moves to the next round number in the units on screen.
    private func step(up: Bool) {
        let value = units.speedValue(sim.speed)
        let size: Double
        if value < (up ? 9.99 : 10.01) {
            size = 0.5
        } else if value < (up ? 29.99 : 30.01) {
            size = 1
        } else {
            size = 5
        }
        let steps = up ? (value / size + 0.01).rounded(.down) + 1 : (value / size - 0.01).rounded(.up) - 1
        apply(steps * size)
    }

    /// `value` is in the units on screen.
    private func apply(_ value: Double) {
        let kmh = value / units.speedValue(1)
        sim.speed = min(Self.fastest, max(Self.slowest, kmh))
    }
}

/// A row of equal choices with 44-point targets, for use inside a card.
struct ControlChoiceBar<Item: Hashable & Identifiable, Content: View>: View {
    @Environment(\.palette) private var palette
    private let items: [Item]
    private let selected: Item
    private let select: (Item) -> Void
    private let content: (Item) -> Content
    @Namespace private var highlight

    init(items: [Item], selected: Item, select: @escaping (Item) -> Void,
         @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.selected = selected
        self.select = select
        self.content = content
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in button(item) }
        }
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func button(_ item: Item) -> some View {
        let isSelected = item == selected
        return Button { select(item) } label: {
            content(item)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isSelected ? palette.onAccent : Color.primary)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background { if isSelected { selection } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var selection: some View {
        Capsule()
            .fill(palette.accent)
            .padding(3)
            .matchedGeometryEffect(id: "selection", in: highlight)
    }
}
