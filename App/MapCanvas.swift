import MapKit
import SwiftUI

/// The map: the planned route and stops, the running route, and the simulated position.
struct MapCanvas: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("mapStyle") private var mapStyle = "standard"
    @Binding private var isFollowing: Bool

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    /// Where the marker is drawn. Follows `sim.position`, but gliding.
    @State private var shown: CLLocationCoordinate2D?
    /// The stops the running route was planned from. Any other stop is a pin placed since.
    @State private var runningStops: Set<Stop.ID> = []
    @State private var memory = MapMemory()

    init(isFollowing: Binding<Bool>) {
        _isFollowing = isFollowing
    }

    var body: some View {
        GeometryReader { geometry in
            MapReader { proxy in
                map
                    .onTapGesture { point in
                        if let coordinate = proxy.convert(point, from: .local) { tapped(point, coordinate) }
                    }
                    .onChange(of: Spot(sim.position), initial: true) { old, new in
                        moved(from: old, to: new, proxy: proxy, visible: geometry.frame(in: .global))
                    }
            }
            .onChange(of: geometry.size) { memory.resizedAt = .now }
        }
        .onChange(of: planner.focus, initial: true) { _, focus in
            if let focus { show(focus.region) }
        }
        .onChange(of: camera.positionedByUser) { _, byUser in
            if byUser { stopFollowingIfPanned() }
        }
        .onChange(of: sim.route != nil, initial: true) { _, isRunning in
            if isRunning { runningStops = Set(planner.stops.map(\.id)) } else { routeEnded() }
        }
    }

    // MARK: Content

    /// Rotation is off so that "up" on the joystick is always north.
    private var map: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            if sim.position == nil { UserAnnotation() }
            previewContent
            activeContent
            stopsContent
            markerContent
        }
        .mapStyle(style)
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .continuous) { cameraMoved(to: $0) }
    }

    private var style: MapStyle {
        switch mapStyle {
        case "hybrid": return .hybrid
        case "imagery": return .imagery
        default: return .standard
        }
    }

    /// Whether the plan on screen is the one now running, perhaps with a pin added since. Its line is already drawn.
    private var isRunningPlan: Bool {
        sim.route != nil && planner.stops.contains { runningStops.contains($0.id) }
    }

    @MapContentBuilder
    private var previewContent: some MapContent {
        if let preview = planner.preview, !isRunningPlan {
            MapPolyline(memory.previewLine(for: preview).whole)
                .stroke(palette.pin, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [6, 9]))
        }
    }

    @MapContentBuilder
    private var activeContent: some MapContent {
        if let route = sim.route {
            let line = memory.activeLine(for: route)
            let split = line.split(done: sim.travelled, isReturning: sim.isReturning)
            // The near part starts at the start of the route. On the way back, that is what is still ahead.
            let near = sim.isReturning ? palette.accent : Self.travelled
            let far = sim.isReturning ? Self.travelled : palette.accent
            if sim.passLength > route.length + 1, let closing = line.closing {
                MapPolyline(closing).stroke(palette.accent, style: Self.solid)
            }
            MapPolyline(line.whole).stroke(far, style: Self.solid)
            if let head = split.head {
                MapPolyline(head).stroke(near, style: Self.solid)
            }
            if let tip = split.tip {
                MapPolyline(tip).stroke(near, style: Self.solid)
            }
        }
    }

    private static let solid = StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
    private static let travelled = Color(uiColor: .systemGray2)

    @MapContentBuilder
    private var stopsContent: some MapContent {
        if planner.mode == .route {
            ForEach(Array(planner.stops.enumerated()), id: \.element.id) { item in
                if isLatePin(item.element) {
                    Marker(item.element.name ?? "Pin", coordinate: item.element.coordinate).tint(palette.pin)
                } else {
                    Annotation(item.element.name ?? "Stop \(item.offset + 1)", coordinate: item.element.coordinate) {
                        StopBadge(number: item.offset + 1, color: isRunningPlan ? palette.accent : palette.pin)
                    }
                    .annotationTitles(item.element.name == nil ? .hidden : .automatic)
                }
            }
        } else if let pin = planner.pin, !isSimulated(at: pin.coordinate) {
            Marker(pin.name ?? "Pin", coordinate: pin.coordinate).tint(palette.pin)
        }
    }

    @MapContentBuilder
    private var markerContent: some MapContent {
        if let shown {
            Annotation("Simulated location", coordinate: shown) {
                SimulatedMarker(icon: sim.pace.icon, heading: sim.heading)
            }
            .annotationTitles(.hidden)
        }
    }

    /// A pin placed while a route runs, as somewhere to teleport to. It is not part of the route.
    private func isLatePin(_ stop: Stop) -> Bool {
        guard sim.route != nil, !runningStops.contains(stop.id) else { return false }
        return isRunningPlan || planner.stops.count == 1
    }

    /// The marker already shows this spot, so a pin on top of it would only hide it.
    private func isSimulated(at coordinate: CLLocationCoordinate2D) -> Bool {
        guard let position = sim.position else { return false }
        return Geometry.distance(position, coordinate) < 10
    }

    // MARK: Taps

    /// Waits briefly before placing, so that double-tapping to zoom doesn't leave a pin behind.
    private func tapped(_ point: CGPoint, _ coordinate: CLLocationCoordinate2D) {
        if let waiting = memory.pendingTap {
            waiting.task.cancel()
            memory.pendingTap = nil
            if hypot(point.x - waiting.point.x, point.y - waiting.point.y) < 44 { return }
            place(waiting.coordinate)
        }
        let distance = memory.view?.distance
        let task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            memory.pendingTap = nil
            // The tap turned into a one-finger zoom.
            if let distance, let now = memory.view?.distance, abs(now / distance - 1) > 0.03 { return }
            place(coordinate)
        }
        memory.pendingTap = MapMemory.PendingTap(point: point, coordinate: coordinate, task: task)
    }

    /// Only ever changes the plan; a running route carries on.
    private func place(_ coordinate: CLLocationCoordinate2D) {
        if planner.mode == .route, let pin = planner.pin, isLatePin(pin) { planner.undo() }
        if planner.mode == .route, planner.trackName == nil, planner.stops.count >= Planner.maxStops {
            sim.message = "A route can have up to \(Planner.maxStops) stops."
            return
        }
        planner.place(coordinate)
        Haptics.tap()
    }

    /// Takes an unused late pin back out, so the plan is again the route that was running.
    private func routeEnded() {
        let hasRunningStops = planner.stops.contains { runningStops.contains($0.id) }
        if planner.mode == .route, hasRunningStops, let pin = planner.pin, !runningStops.contains(pin.id) {
            planner.undo()
        }
        runningStops = []
    }

    // MARK: Camera

    private func show(_ region: MKCoordinateRegion) {
        memory.holdUntil = Date.now.addingTimeInterval(1)
        if let position = sim.position, !region.contains(position) { isFollowing = false }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { camera = .region(region) }
    }

    private func moved(from old: Spot?, to new: Spot?, proxy: MapProxy, visible: CGRect) {
        guard let target = new?.coordinate else {
            shown = nil
            return
        }
        let step = shown.map { Geometry.distance($0, target) } ?? .infinity
        let isJump = step > max(40, sim.speed / 3.6 * 3)
        // Updates arrive every half second, so half a second of steady movement joins them up.
        withAnimation(isJump ? nil : .linear(duration: 0.5)) { shown = target }

        var follows = isFollowing
        if old == nil || (isJump && sim.route == nil) {
            follows = true
            isFollowing = true
        }
        if follows { keepInView(target, proxy: proxy, visible: visible) }
    }

    /// Recentres once the marker leaves the middle of the visible map, instead of on every update.
    private func keepInView(_ target: CLLocationCoordinate2D, proxy: MapProxy, visible: CGRect) {
        let now = Date.now
        guard now > memory.holdUntil, now.timeIntervalSince(memory.userMovedAt) > 0.5 else { return }
        let middle = visible.insetBy(dx: visible.width * 0.2, dy: visible.height * 0.2)
        if let point = proxy.convert(target, to: .global), middle.contains(point) { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) {
            if let view = memory.view, view.distance < 200_000 {
                camera = .camera(MapCamera(centerCoordinate: target, distance: view.distance))
            } else {
                camera = .region(MKCoordinateRegion(center: target, latitudinalMeters: 1200, longitudinalMeters: 1200))
            }
        }
    }

    private func cameraMoved(to context: MapCameraUpdateContext) {
        let now = Date.now
        let view = MapMemory.Visible(region: context.region, distance: context.camera.distance)
        // A pause in updates means a new gesture, measured from where the map was resting.
        if now.timeIntervalSince(memory.movedAt) > 0.3 { memory.gestureStart = memory.view }
        memory.view = view
        memory.movedAt = now
        if camera.positionedByUser { stopFollowingIfPanned() }
    }

    /// Zooming keeps following as long as the marker is still on screen; panning doesn't.
    private func stopFollowingIfPanned() {
        // The panel growing or shrinking shifts the map too, but that isn't the user.
        guard Date.now.timeIntervalSince(memory.resizedAt) > 0.6 else { return }
        memory.userMovedAt = .now
        guard isFollowing, let position = sim.position, let view = memory.view else { return }
        if !view.region.contains(position) || (memory.gestureStart.map(view.isPanned(from:)) ?? false) {
            isFollowing = false
        }
    }
}

// MARK: - Markers

private struct SimulatedMarker: View {
    @Environment(\.palette) private var palette
    let icon: String
    let heading: Double?
    /// Not limited to 0...360, so turning from 350° to 10° goes the short way.
    @State private var angle = 0.0

    var body: some View {
        ZStack {
            arrow
            Circle()
                .fill(palette.accent)
                .frame(width: 36, height: 36)
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.onAccent)
        }
        .frame(width: 68, height: 68)
        .allowsHitTesting(false)
        .onChange(of: heading, initial: true) { old, new in
            guard let new else { return }
            let turn = Geometry.wrap(new - angle)
            withAnimation(old == nil ? nil : .snappy) { angle += turn }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Simulated location")
    }

    /// White edge, because the arrow usually lies on a route of the same colour.
    private var arrow: some View {
        ZStack {
            Image(systemName: "arrowtriangle.up.fill").font(.system(size: 20)).foregroundStyle(.white)
            Image(systemName: "arrowtriangle.up.fill").font(.system(size: 13)).foregroundStyle(palette.accent)
        }
        .offset(y: -25)
        .rotationEffect(.degrees(angle))
        .opacity(heading == nil ? 0 : 1)
    }
}

private struct StopBadge: View {
    let number: Int
    let color: Color

    var body: some View {
        Text("\(number)")
            .font(.system(size: 14, weight: .bold))
            .monospacedDigit()
            // White in light mode and black in dark mode, where the fill is a light colour.
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(width: 28, height: 28)
            .background(color, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            .allowsHitTesting(false)
            .accessibilityLabel("Stop \(number)")
    }
}

// MARK: - Helpers

/// A coordinate that can be compared.
private struct Spot: Equatable {
    let latitude: Double
    let longitude: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init?(_ coordinate: CLLocationCoordinate2D?) {
        guard let coordinate else { return nil }
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }
}

private extension MKCoordinateRegion {
    func contains(_ c: CLLocationCoordinate2D) -> Bool {
        abs(c.latitude - center.latitude) <= span.latitudeDelta / 2
            && abs(Geometry.wrap(c.longitude - center.longitude)) <= span.longitudeDelta / 2
    }
}

/// Things the map must remember between gestures that should not cause a redraw.
private final class MapMemory {
    struct Visible {
        let region: MKCoordinateRegion
        let distance: Double

        func isPanned(from start: Visible) -> Bool {
            if abs(distance / max(1, start.distance) - 1) > 0.05 { return false }
            let up = abs(region.center.latitude - start.region.center.latitude) / max(1e-9, region.span.latitudeDelta)
            let across = abs(Geometry.wrap(region.center.longitude - start.region.center.longitude))
                / max(1e-9, region.span.longitudeDelta)
            return max(up, across) > 0.05
        }
    }

    struct PendingTap {
        let point: CGPoint
        let coordinate: CLLocationCoordinate2D
        let task: Task<Void, Never>
    }

    var view: Visible?
    var gestureStart: Visible?
    var movedAt = Date.distantPast
    var userMovedAt = Date.distantPast
    var resizedAt = Date.distantPast
    var holdUntil = Date.distantPast
    var pendingTap: PendingTap?

    private var active: RouteLine?
    private var preview: RouteLine?

    func activeLine(for route: Route) -> RouteLine {
        if let active, active.key == RouteKey(route) { return active }
        let line = RouteLine(route)
        active = line
        return line
    }

    func previewLine(for route: Route) -> RouteLine {
        if let preview, preview.key == RouteKey(route) { return preview }
        let line = RouteLine(route)
        preview = line
        return line
    }
}

/// Tells routes apart without comparing every point.
private struct RouteKey: Equatable {
    let count: Int
    let length: Double
    let first: Spot?
    let inner: Spot?
    let last: Spot?

    init(_ route: Route) {
        count = route.points.count
        length = route.length
        first = Spot(route.points.first)
        inner = Spot(route.points[route.points.count / 3])
        last = Spot(route.points.last)
    }
}

/// A route's overlays, built once. As the marker moves, only a short piece behind it is rebuilt.
private final class RouteLine {
    struct Split {
        var head: MKPolyline?
        var tip: MKPolyline?
    }

    let key: RouteKey
    let whole: MKPolyline
    /// The straight leg that joins the end to the start when looping.
    let closing: MKPolyline?

    private let route: Route
    private let marks: [Double]
    private let blockSize: Int
    private var headBlock = 0
    private var headLine: MKPolyline?
    private var last: (metres: Double, split: Split)?

    init(_ route: Route) {
        self.route = route
        key = RouteKey(route)
        whole = RouteLine.polyline(route.points)
        blockSize = max(32, route.points.count / 64)

        var marks = [0.0]
        marks.reserveCapacity(route.points.count)
        for (a, b) in zip(route.points, route.points.dropFirst()) {
            marks.append((marks.last ?? 0) + Geometry.distance(a, b))
        }
        self.marks = marks

        let start = route.points[0], end = route.points[route.points.count - 1]
        closing = Geometry.distance(end, start) > 1 ? RouteLine.polyline([end, start]) : nil
    }

    /// The part of the route between its start and the marker, in two pieces.
    func split(done: Double, isReturning: Bool) -> Split {
        let metres = min(route.length, max(0, isReturning ? route.length - done : done))
        if let last, last.metres == metres { return last.split }

        let index = lastPoint(before: metres)
        let block = index / blockSize
        if block != headBlock {
            headBlock = block
            headLine = block == 0 ? nil : RouteLine.polyline(Array(route.points[0...(block * blockSize)]))
        }
        var tip: MKPolyline?
        if metres > 0 {
            let points = Array(route.points[(block * blockSize)...index]) + [route.position(at: metres)]
            tip = RouteLine.polyline(points)
        }
        let split = Split(head: headLine, tip: tip)
        last = (metres, split)
        return split
    }

    private func lastPoint(before metres: Double) -> Int {
        var low = 0, high = marks.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if marks[middle] <= metres { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private static func polyline(_ points: [CLLocationCoordinate2D]) -> MKPolyline {
        MKPolyline(coordinates: points, count: points.count)
    }
}
