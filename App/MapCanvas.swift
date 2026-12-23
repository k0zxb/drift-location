import MapKit
import SwiftUI

/// The map: the planned route and stops, the running route, and the simulated position.
struct MapCanvas: View {
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("mapStyle") private var mapStyle = "standard"
    @Binding private var isFollowing: Bool

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    /// Where the marker is drawn. Follows `sim.position`, but gliding.
    @State private var shown: CLLocationCoordinate2D?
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

    /// The running route is usually the planned one, so the plan is only drawn when it differs.
    private var isRunningPlan: Bool {
        guard let active = sim.route, let preview = planner.preview else { return false }
        return RouteKey(active) == RouteKey(preview)
    }

    @MapContentBuilder
    private var previewContent: some MapContent {
        if let preview = planner.preview, !isRunningPlan {
            MapPolyline(memory.previewLine(for: preview).whole)
                .stroke(Theme.pin, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [6, 9]))
        }
    }

    @MapContentBuilder
    private var activeContent: some MapContent {
        if let route = sim.route {
            let line = memory.activeLine(for: route)
            let split = line.split(progress: sim.progress, loops: sim.repeatMode == .loop, at: sim.position)
            // `split` measures from the start of the route. On the way back, that part is what is still ahead.
            let near = split.isReversed ? Theme.accent : Self.travelled
            let far = split.isReversed ? Self.travelled : Theme.accent
            if sim.repeatMode == .loop, let closing = line.closing {
                MapPolyline(closing).stroke(Theme.accent, style: Self.solid)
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
                Annotation(item.element.name ?? "Stop \(item.offset + 1)", coordinate: item.element.coordinate) {
                    StopBadge(number: item.offset + 1, color: isRunningPlan ? Theme.accent : Theme.pin)
                }
                .annotationTitles(item.element.name == nil ? .hidden : .automatic)
            }
        } else if let pin = planner.pin, !isSimulated(at: pin.coordinate) {
            Marker(pin.name ?? "Pin", coordinate: pin.coordinate).tint(Theme.pin)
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
        if planner.mode == .route, planner.trackName == nil, planner.stops.count >= Planner.maxStops {
            sim.message = "A route can have up to \(Planner.maxStops) stops."
            return
        }
        planner.place(coordinate)
        Haptics.tap()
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
    let icon: String
    let heading: Double?
    /// Not limited to 0...360, so turning from 350° to 10° goes the short way.
    @State private var angle = 0.0

    var body: some View {
        ZStack {
            arrow
            Circle()
                .fill(Theme.accent)
                .frame(width: 36, height: 36)
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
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
            Image(systemName: "arrowtriangle.up.fill").font(.system(size: 13)).foregroundStyle(Theme.accent)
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
        var isReversed: Bool
    }

    let key: RouteKey
    let whole: MKPolyline
    /// The straight leg that joins the end to the start when looping.
    let closing: MKPolyline?

    private let route: Route
    private let marks: [Double]
    private let closingLength: Double
    private let blockSize: Int
    private var headBlock = 0
    private var headLine: MKPolyline?
    private var isReversed = false
    private var last: (metres: Double, split: Split)?

    init(_ route: Route) {
        self.route = route
        key = RouteKey(route)
        whole = Self.polyline(route.points)
        blockSize = max(32, route.points.count / 64)

        var marks = [0.0]
        marks.reserveCapacity(route.points.count)
        for (a, b) in zip(route.points, route.points.dropFirst()) {
            marks.append((marks.last ?? 0) + Geometry.distance(a, b))
        }
        self.marks = marks

        let start = route.points[0], end = route.points[route.points.count - 1]
        closingLength = Geometry.distance(end, start)
        closing = closingLength > 1 ? Self.polyline([end, start]) : nil
    }

    /// The part of the route between its start and the marker, in two pieces.
    func split(progress: Double, loops: Bool, at position: CLLocationCoordinate2D?) -> Split {
        let done = progress * (route.length + (loops ? closingLength : 0))
        if done > route.length {
            // On the closing leg: the route itself is all behind.
            return Split(head: whole, tip: nil, isReversed: false)
        }
        if let position { updateDirection(done: done, position: position) }

        let metres = min(route.length, max(0, isReversed ? route.length - done : done))
        if let last, last.metres == metres, last.split.isReversed == isReversed { return last.split }

        let index = lastPoint(before: metres)
        let block = index / blockSize
        if block != headBlock {
            headBlock = block
            headLine = block == 0 ? nil : Self.polyline(Array(route.points[0...(block * blockSize)]))
        }
        let tip = Array(route.points[(block * blockSize)...index]) + [route.position(at: metres)]
        let split = Split(head: headLine, tip: metres > 0 ? Self.polyline(tip) : nil, isReversed: isReversed)
        last = (metres, split)
        return split
    }

    /// Going back and forth, the engine measures each pass from where it began, so the position tells the direction.
    private func updateDirection(done: Double, position: CLLocationCoordinate2D) {
        let forward = Geometry.distance(route.position(at: done), position)
        let backward = Geometry.distance(route.position(at: route.length - done), position)
        // The two agree halfway along; keep the current direction unless the other is clearly right.
        if isReversed ? forward + 1 < backward : backward + 1 < forward { isReversed.toggle() }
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
