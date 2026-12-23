import CoreLocation
import SwiftUI

/// The bottom card. Shows only what is useful for the current mode and state.
struct ControlPanel: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @AppStorage("units") private var units = Units.system
    @State private var showsStops = false
    /// The pin already acted on, so it isn't offered again once the simulation moves away from it.
    @State private var usedPin: Stop.ID?

    private let onSaveRoute: () -> Void
    private let onSavePlace: (Stop) -> Void

    init(onSaveRoute: @escaping () -> Void, onSavePlace: @escaping (Stop) -> Void) {
        self.onSaveRoute = onSaveRoute
        self.onSavePlace = onSavePlace
    }

    var body: some View {
        VStack(spacing: Theme.gap) {
            if let unfinished = sim.unfinished, !sim.isOn {
                resumeSection(unfinished)
            } else {
                if sim.route == nil { modeSwitch }
                content
            }
        }
        .padding(14)
        .frame(maxWidth: 520)
        .card()
        .animation(.snappy, value: cardState)
        .onChange(of: sim.route != nil, initial: true) { _, hasRoute in
            if hasRoute { usedPin = planner.pin?.id }
        }
        .onChange(of: planner.stops.count) { _, count in
            if count < 2 { showsStops = false }
        }
        .onChange(of: hasArrived) { _, arrived in
            if arrived { Haptics.success() }
        }
    }

    private var modeSwitch: some View {
        ControlChoiceBar(items: Mode.allCases, selected: planner.mode, select: { planner.mode = $0 }) { mode in
            Text(mode.title)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let busyText {
            busySection(busyText)
        } else if let route = sim.route {
            if hasArrived { arrivedSection(route) } else { runningSection }
        } else {
            switch planner.mode {
            case .teleport: teleportSection
            case .route: routeSection
            case .joystick: joystickSection
            }
        }
    }

    // MARK: State

    /// Everything that changes the card's shape, so one animation covers it.
    private struct CardState: Equatable {
        var mode: Mode
        var hasRoute: Bool
        var arrived: Bool
        var busy: Bool
        var isOn: Bool
        var stops: Int
        var hasNote: Bool
        var showsStops: Bool
        var offersPin: Bool
        var offersResume: Bool
        var waiting: Bool
    }

    private var cardState: CardState {
        CardState(mode: planner.mode, hasRoute: sim.route != nil, arrived: hasArrived, busy: busyText != nil,
               isOn: sim.isOn, stops: planner.stops.count, hasNote: routeNote != nil,
               showsStops: showsStops, offersPin: unusedPin != nil,
               offersResume: sim.unfinished != nil, waiting: sim.waitLeft > 0)
    }

    private var busyText: String? {
        switch sim.status {
        case .working(let stage): return stage
        case .stopping: return "Restoring your real location…"
        case .idle, .active, .reconnecting: return nil
        }
    }

    private var hasArrived: Bool {
        sim.route != nil && sim.repeatMode == .once && !sim.isMoving && sim.progress >= 0.999
    }

    /// A pass ends at the route's start after coming back, or after a loop's closing leg.
    private func endedAtStart(_ route: Route) -> Bool {
        let hasClosingLeg = sim.passLength > route.length + 0.01
        return sim.isReturning != hasClosingLeg
    }

    private func isHere(_ pin: Stop) -> Bool {
        guard let position = sim.position else { return false }
        return Geometry.distance(position, pin.coordinate) < 5
    }

    /// A pin placed since the route or joystick started.
    private var unusedPin: Stop? {
        guard let pin = planner.pin, pin.id != usedPin, !isHere(pin) else { return nil }
        return pin
    }

    // MARK: Actions

    private func teleport(to pin: Stop) {
        Haptics.tap()
        let wasOnRoute = sim.route != nil
        usedPin = pin.id
        sim.teleport(to: pin.coordinate)
        // Otherwise the pin would stay behind as an extra stop on the old route.
        if wasOnRoute { planner.mode = .teleport }
    }

    private func start(_ route: Route?) {
        guard let route else { return }
        Haptics.tap()
        usedPin = planner.pin?.id
        showsStops = false
        sim.start(route: route, to: planner.destination)
    }

    // MARK: Picking up where it was cut off

    @ViewBuilder
    private func resumeSection(_ state: Unfinished) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Carry on where you left off?").font(.headline)
            Text(resumeText(state))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                sim.continueUnfinished()
            } label: {
                Text("Continue").lineLimit(1)
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("No thanks") { sim.dismissUnfinished() }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func resumeText(_ state: Unfinished) -> String {
        let when = state.date.formatted(.relative(presentation: .named))
        guard let leg = state.leg else { return "Your simulated location was cut off \(when)." }
        let goal = state.name.map { " to \($0)" } ?? ""
        return "Your route\(goal) was cut off \(when), \(Int((leg.progress * 100).rounded())) percent of the way."
    }

    private func startJoystick() {
        Haptics.tap()
        usedPin = planner.pin?.id
        sim.enableJoystick(startingAt: planner.pin?.coordinate)
    }

    private func stop() {
        Haptics.tap()
        sim.stop()
    }

    // MARK: Shared pieces

    private func stopButton(wide: Bool) -> some View {
        Button(action: stop) {
            Text(wide ? "Stop simulating" : "Stop")
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(SecondaryButtonStyle(tint: .red))
        .disabled(sim.status == .stopping)
        .accessibilityHint("Restores your real location")
    }

    /// The main action, with Stop beside it while anything is simulated.
    private func actionRow(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: action) {
                Text(title).lineLimit(1).minimumScaleFactor(0.7)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!isEnabled)
            if sim.isOn { stopButton(wide: false) }
        }
    }

    private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { PanelIcon(name: icon) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }

    private func pinText(_ pin: Stop, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pin.name ?? pin.coordinateText)
                .font(.headline)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
    }

    private func busySection(_ text: String) -> some View {
        VStack(spacing: Theme.gap) {
            HStack(spacing: 10) {
                ProgressView()
                Text(text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            stopButton(wide: true)
        }
    }

    // MARK: Teleport

    @ViewBuilder
    private var teleportSection: some View {
        if let pin = planner.pin {
            let here = isHere(pin)
            HStack(spacing: 4) {
                pinText(pin, detail: here ? "Simulated here now" : (pin.name == nil ? nil : pin.coordinateText))
                iconButton("bookmark", "Save this place") { onSavePlace(pin) }
            }
            if !here {
                actionRow("Teleport here") { teleport(to: pin) }
            } else if sim.isOn {
                stopButton(wide: true)
            }
        } else {
            hint("Tap the map to drop a pin")
                .frame(minHeight: 32)
            if sim.isOn { stopButton(wide: true) }
        }
    }

    // MARK: Joystick

    @ViewBuilder
    private var joystickSection: some View {
        if sim.isOn {
            hint("Drag the pad to move. Lock it to keep going after you let go.")
            SpeedControl()
            if let pin = unusedPin {
                actionRow("Teleport here") { teleport(to: pin) }
            } else {
                stopButton(wide: true)
            }
        } else {
            if let pin = planner.pin {
                pinText(pin, detail: "Starting point")
            } else {
                hint("Starts from your real location. Tap the map to start somewhere else.")
            }
            actionRow("Start here", action: { startJoystick() })
        }
    }

    // MARK: Planning a route

    @ViewBuilder
    private var routeSection: some View {
        if planner.stops.count < 2 {
            HStack(spacing: 4) {
                hint(planner.stops.isEmpty ? "Tap the map where the route should start" : "Now tap where it should go next")
                if !planner.stops.isEmpty {
                    iconButton("arrow.uturn.backward", "Remove the first stop") { planner.undo() }
                }
            }
            .frame(minHeight: 44)
            if sim.isOn { stopButton(wide: true) }
        } else {
            routeSummary
            if let routeNote {
                Text(routeNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            if showsStops && planner.trackName == nil { StopList() }
            SpeedControl()
            actionRow("Start route", isEnabled: planner.preview != nil) { start(planner.preview) }
        }
    }

    private var routeNote: String? {
        guard sim.route == nil, planner.mode == .route, planner.stops.count >= 2, !planner.isPlanning else { return nil }
        if planner.preview == nil { return "These stops are too close together. Add one farther away." }
        if planner.straightLegs == 1 { return "Apple Maps has no directions for one part, so it goes in a straight line." }
        if planner.straightLegs > 1 {
            return "Apple Maps has no directions for \(planner.straightLegs) parts, so they go in straight lines."
        }
        return nil
    }

    private var routeSummary: some View {
        HStack(spacing: 0) {
            if let track = planner.trackName {
                summaryText(detail: track, chevron: nil)
            } else {
                Button { showsStops.toggle() } label: {
                    summaryText(detail: stopCountText, chevron: showsStops ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsStops ? "Hides the list of stops" : "Shows the list of stops")
                iconButton("arrow.uturn.backward", "Remove the last stop") { planner.undo() }
            }
            RepeatMenu(showsTitle: false)
            moreMenu
        }
    }

    private var stopCountText: String {
        let count = planner.stops.count
        return count >= Planner.maxStops ? "\(count) stops, the most allowed" : "\(count) stops"
    }

    private func summaryText(detail: String, chevron: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            routeHeadline
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                Text(detail).lineLimit(1)
                if let chevron { Image(systemName: chevron).font(.caption2.weight(.bold)) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.leading, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var routeHeadline: some View {
        if planner.isPlanning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Finding a route…")
            }
        } else if let preview = planner.preview {
            let waits = Journey(preview, mode: sim.repeatMode).waitingAhead
            let seconds = sim.travelTime(preview.length) + waits
            Text("\(units.distance(preview.length)), \(sim.drivesRealistically ? "about " : "")\(Units.duration(seconds))")
        } else {
            Text("No route")
        }
    }

    private var moreMenu: some View {
        Menu {
            Button { planner.reverse() } label: { Label("Reverse", systemImage: "arrow.left.arrow.right") }
            if planner.trackName == nil {
                Menu {
                    Menu("Every stop") { WaitChoices(selected: sameWait) { planner.setWait($0) } }
                    ForEach(Array(planner.stops.enumerated()), id: \.element.id) { index, stop in
                        Menu(stop.name ?? "Stop \(index + 1)") {
                            WaitChoices(selected: stop.wait) { planner.setWait($0, at: stop.id) }
                        }
                    }
                } label: {
                    Label("Wait at stops", systemImage: "clock")
                }
                Button(action: onSaveRoute) { Label("Save route", systemImage: "bookmark") }
            }
            Button(role: .destructive) { planner.clear() } label: { Label("Clear", systemImage: "trash") }
        } label: {
            PanelIcon(name: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Route options")
    }

    /// The wait shared by all stops, or nil when they differ.
    private var sameWait: Double? {
        let waits = Set(planner.stops.map(\.wait))
        return waits.count == 1 ? waits.first : nil
    }

    // MARK: Running a route

    @ViewBuilder
    private var runningSection: some View {
        RouteProgress()
        if sim.waitLeft > 0 {
            Button {
                Haptics.tap()
                sim.skipWait()
            } label: {
                Label("Go now", systemImage: "forward.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
        }
        if let pin = unusedPin { pinOffer(pin) }
        SpeedControl()
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                sim.togglePause()
            } label: {
                Label(sim.isMoving ? "Pause" : "Resume", systemImage: sim.isMoving ? "pause.fill" : "play.fill")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
            stopButton(wide: false)
        }
    }

    private func pinOffer(_ pin: Stop) -> some View {
        HStack(spacing: 4) {
            pinText(pin, detail: nil)
            iconButton("xmark", "Remove this pin") { planner.undo() }
            Button { teleport(to: pin) } label: {
                Text("Teleport here")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(palette.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func arrivedSection(_ route: Route) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Arrived").font(.headline)
                Text("Staying at the \(endedAtStart(route) ? "start" : "end") of the \(units.distance(route.length)) route")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 4)
        if let pin = unusedPin { pinOffer(pin) }
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                usedPin = planner.pin?.id
                sim.togglePause() // After arriving, this sets off again from where we are.
            } label: {
                Text("Run it back").lineLimit(1).minimumScaleFactor(0.7)
            }
            .buttonStyle(PrimaryButtonStyle())
            // At the start already, this would do the same as the button beside it.
            if !endedAtStart(route) {
                Button { start(route) } label: {
                    Text("Start again").lineLimit(1).minimumScaleFactor(0.7)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        HStack(spacing: 10) {
            // Leaves the route but keeps the simulated spot, which brings the mode switch back.
            Button { sim.cancelRoute() } label: {
                Text("Stay here").lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityHint("Closes the route and keeps this location")
            stopButton(wide: false)
        }
    }
}

// MARK: - Parts

private extension Stop {
    var coordinateText: String { String(format: "%.5f, %.5f", latitude, longitude) }
}

private struct PanelIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// How long to stay at a stop, for use inside a menu.
private struct WaitChoices: View {
    let selected: Double?
    let choose: (Double) -> Void
    private let minutes: [Double] = [0, 1, 2, 5, 10, 15, 30, 60, 120]

    var body: some View {
        ForEach(minutes, id: \.self) { value in
            Button { choose(value * 60) } label: {
                let title = value == 0 ? "Don't wait" : Units.duration(value * 60)
                if selected == value * 60 { Label(title, systemImage: "checkmark") } else { Text(title) }
            }
        }
    }
}

/// What happens at the end of the route. While one is running it can also end it without going back to the real location.
private struct RepeatMenu: View {
    @EnvironmentObject private var sim: Simulator
    let showsTitle: Bool

    var body: some View {
        Menu {
            Picker("At the end", selection: $sim.repeatMode) {
                ForEach(RepeatMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.icon).tag(mode)
                }
            }
            if sim.route != nil {
                Divider()
                Button { sim.cancelRoute() } label: {
                    Label("End route and stay here", systemImage: "mappin")
                }
            }
        } label: {
            if showsTitle { titled } else { PanelIcon(name: sim.repeatMode.icon) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Repeat")
        .accessibilityValue(sim.repeatMode.title)
    }

    private var titled: some View {
        HStack(spacing: 6) {
            Image(systemName: sim.repeatMode.icon)
            Text(sim.repeatMode.title).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .contentShape(Capsule())
    }
}

/// Distance and time left, with a bar that can be dragged to jump along the route.
private struct RouteProgress: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @AppStorage("units") private var units = Units.system
    /// Where the finger is. While set, it is shown instead of the live progress.
    @State private var target: Double?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(units.distance(left.metres)) left")
                        .font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                RepeatMenu(showsTitle: true)
            }
            bar
        }
        .padding(.leading, 4)
    }

    private var left: (metres: Double, seconds: Double) {
        if let target {
            let metres = sim.passLength * (1 - target)
            return (metres, sim.travelTime(metres))
        }
        return sim.remaining ?? (0, 0)
    }

    private var detail: String {
        if target != nil { return "Let go to jump here" }
        guard sim.isMoving else { return "Paused" }
        if sim.waitLeft > 0 {
            let seconds = Int(sim.waitLeft.rounded(.up))
            return String(format: "Waiting here, %d:%02d left", seconds / 60, seconds % 60)
        }
        return "\(sim.drivesRealistically ? "About " : "")\(Units.duration(left.seconds)) at \(units.speed(sim.speed))"
    }

    private var bar: some View {
        Slider(value: position, in: 0...1) { editing in
            if editing {
                target = sim.progress
            } else if let target {
                sim.seek(to: target)
                self.target = nil
                Haptics.tap()
            }
        }
        .tint(palette.accent)
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route progress")
        .accessibilityValue("\(Int((sim.progress * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: sim.seek(to: min(1, sim.progress + 0.05))
            case .decrement: sim.seek(to: max(0, sim.progress - 0.05))
            @unknown default: break
            }
        }
    }

    private var position: Binding<Double> {
        Binding(get: { target ?? min(1, max(0, sim.progress)) },
                set: { if target != nil { target = $0 } })
    }
}

/// The planned stops, in order. Always in edit mode so the delete and reorder controls are visible.
private struct StopList: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var planner: Planner
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 44

    var body: some View {
        List {
            ForEach(Array(planner.stops.enumerated()), id: \.element.id) { index, stop in
                row(index + 1, stop)
            }
            .onMove { planner.moveStops(from: $0, to: $1) }
            .onDelete { offsets in
                let ids = offsets.map { planner.stops[$0].id }
                ids.forEach { planner.removeStop($0) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .environment(\.defaultMinListRowHeight, rowHeight)
        // Three and a half rows, so it is clear that a longer list scrolls.
        .frame(height: min(CGFloat(planner.stops.count), 3.5) * rowHeight)
    }

    private func row(_ number: Int, _ stop: Stop) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .foregroundStyle(.secondary)
                .frame(minWidth: 20)
            Text(stop.name ?? stop.coordinateText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                WaitChoices(selected: stop.wait) { planner.setWait($0, at: stop.id) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    if stop.wait > 0 { Text(Units.duration(stop.wait)) }
                }
                .foregroundStyle(stop.wait > 0 ? palette.accent : Color.secondary)
                .frame(minWidth: 40, minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Wait at stop \(number)")
            .accessibilityValue(stop.wait > 0 ? Units.duration(stop.wait) : "None")
        }
        .font(.subheadline)
        .monospacedDigit()
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }
}
