import SwiftUI

/// Steers the simulated location. Up is always north, because the map doesn't rotate.
/// The lock keeps the last direction going after the finger lifts.
struct JoystickPad: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @Environment(\.scenePhase) private var scenePhase
    /// What `sim.stick` was last set to: x east, y north, length 0...1.
    @State private var tilt = CGVector.zero
    @State private var isLocked = false
    /// Also resets when the system cancels the touch, which `onEnded` would miss.
    @GestureState private var isDragging = false

    private let size: CGFloat = 132
    private let knobSize: CGFloat = 46
    /// How far the knob moves, leaving room for the north mark.
    private let knobTravel: CGFloat = 31
    /// How far the finger moves for full speed.
    private let fingerTravel: CGFloat = 46

    init() {}

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            lockButton
            pad
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { release() }
        }
        .onChange(of: scenePhase) { _, phase in
            // A locked direction keeps going, so the user can walk while using another app.
            if phase != .active, !isLocked { reset() }
        }
        .onChange(of: sim.isOn) { _, isOn in
            if !isOn { reset() }
        }
        .onChange(of: sim.position?.latitude) { _, _ in
            // Something else, such as a teleport, let go of the stick.
            if !isDragging, tilt != .zero, sim.stick == .zero { reset() }
        }
        .onAppear {
            // Shows a direction that is already being held.
            tilt = sim.stick
            isLocked = tilt != .zero
        }
        .onDisappear {
            sim.stick = .zero
            tilt = .zero
            isLocked = false
        }
    }

    // MARK: Pad

    private var pad: some View {
        ZStack {
            Text("N")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(.primary)
                .offset(y: -(size / 2 - 10))
            Circle()
                .fill(palette.accent)
                .frame(width: knobSize, height: knobSize)
                .offset(x: tilt.dx * knobTravel, y: -tilt.dy * knobTravel)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .surface(Circle())
        .gesture(drag)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Joystick")
        .accessibilityValue(directionText)
        .accessibilityHint("Use actions to choose a direction")
        .accessibilityAction(named: Text("Move north")) { hold(east: 0, north: 1) }
        .accessibilityAction(named: Text("Move south")) { hold(east: 0, north: -1) }
        .accessibilityAction(named: Text("Move east")) { hold(east: 1, north: 0) }
        .accessibilityAction(named: Text("Move west")) { hold(east: -1, north: 0) }
        .accessibilityAction(named: Text("Stop moving")) { reset() }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                let x = value.location.x - size / 2
                let y = value.location.y - size / 2
                let scale = 1 / max(fingerTravel, hypot(x, y))
                point(CGVector(dx: x * scale, dy: -y * scale))
            }
    }

    private var directionText: String {
        guard hypot(tilt.dx, tilt.dy) > 0.08 else { return "Not moving" }
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let degrees = atan2(Double(tilt.dx), Double(tilt.dy)) * 180 / .pi
        let index = Int(((degrees + 360) / 45).rounded()) % 8
        return "Moving \(names[index])"
    }

    // MARK: Lock

    private var lockButton: some View {
        Button(action: toggleLock) {
            HStack(spacing: 6) {
                Image(systemName: isLocked ? "lock.fill" : "lock.open")
                if isLocked { Text("Unlock").lineLimit(1) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isLocked ? palette.accent : Color.primary)
            .padding(.horizontal, isLocked ? 14 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .surface(Capsule())
        .accessibilityLabel(isLocked ? "Unlock joystick" : "Lock joystick")
        .accessibilityHint(isLocked ? "Stops moving" : "Keeps moving in the same direction after you let go")
    }

    private func toggleLock() {
        Haptics.tap()
        if !isLocked {
            withAnimation(.snappy) { isLocked = true }
        } else if isDragging {
            withAnimation(.snappy) { isLocked = false }
        } else {
            reset()
        }
    }

    // MARK: Movement

    private func point(_ new: CGVector) {
        let wasAtRim = hypot(tilt.dx, tilt.dy) > 0.98
        if hypot(new.dx, new.dy) > 0.98, !wasAtRim { Haptics.tap() }
        tilt = new
        sim.stick = new
    }

    private func release() {
        // A locked pad let go near the middle means stop, not creep.
        if isLocked, hypot(tilt.dx, tilt.dy) > 0.15 { return }
        withAnimation(.snappy) { tilt = .zero }
        sim.stick = .zero
    }

    /// For VoiceOver: keeps going until told to stop.
    private func hold(east: CGFloat, north: CGFloat) {
        withAnimation(.snappy) {
            isLocked = true
            point(CGVector(dx: east, dy: north))
        }
    }

    private func reset() {
        withAnimation(.snappy) {
            tilt = .zero
            isLocked = false
        }
        sim.stick = .zero
    }
}
