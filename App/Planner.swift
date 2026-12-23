import CoreLocation
import MapKit
import SwiftUI

enum Mode: String, CaseIterable, Identifiable {
    case teleport, route, joystick
    var id: String { rawValue }
    var title: String {
        switch self {
        case .teleport: return "Teleport"
        case .route: return "Route"
        case .joystick: return "Joystick"
        }
    }
    var icon: String {
        switch self {
        case .teleport: return "mappin.and.ellipse"
        case .route: return "point.topleft.down.to.point.bottomright.curvepath"
        case .joystick: return "dpad"
        }
    }
}

struct Stop: Identifiable, Equatable {
    let id = UUID()
    var name: String?
    let latitude: Double
    let longitude: Double
    /// Seconds to stay here before moving on.
    var wait: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init(_ coordinate: CLLocationCoordinate2D, name: String? = nil, wait: Double = 0) {
        self.wait = wait
        latitude = coordinate.latitude
        longitude = coordinate.longitude
        self.name = name
    }
}

/// Where the map should look next. A new id means a new request, even for the same place.
struct Focus: Equatable {
    let id = UUID()
    let region: MKCoordinateRegion
    static func == (a: Focus, b: Focus) -> Bool { a.id == b.id }
}

/// What the user is setting up on the map, before anything is simulated.
@MainActor
final class Planner: ObservableObject {
    static let maxStops = 20

    @Published var mode: Mode = .teleport { didSet { if mode != oldValue { modeChanged() } } }
    @Published private(set) var stops: [Stop] = []
    /// The route through `stops`, ready to start. Nil while there are fewer than two stops or it is loading.
    @Published private(set) var preview: Route?
    @Published private(set) var isPlanning = false
    /// Legs that go in a straight line because Apple Maps had no directions.
    @Published private(set) var straightLegs = 0
    /// Set when the route came from a GPX file; `stops` is then just its two ends.
    @Published private(set) var trackName: String?
    @Published private(set) var focus: Focus?

    private var planTask: Task<Void, Never>?
    private var transport: MKDirectionsTransportType = .walking
    /// How far along the preview each stop is.
    private var marks: [Double] = []

    /// Where the planned route leads.
    var destination: String? { trackName ?? stops.last?.name }

    /// Sets the wait at one stop, or at all of them.
    func setWait(_ seconds: Double, at id: Stop.ID? = nil) {
        for index in stops.indices where id == nil || stops[index].id == id { stops[index].wait = seconds }
        applyWaits()
    }

    private func applyWaits() {
        guard trackName == nil, preview != nil, marks.count == stops.count else { return }
        preview?.waits = zip(marks, stops).filter { $0.1.wait > 0 }.map { Wait(metres: $0.0, seconds: $0.1.wait) }
    }

    var pin: Stop? { stops.last }

    /// A tap on the map, a search result or a saved place.
    func place(_ coordinate: CLLocationCoordinate2D, name: String? = nil, focus shouldFocus: Bool = false) {
        if trackName != nil { clear() }
        let stop = Stop(coordinate, name: name)
        if mode == .route {
            guard stops.count < Self.maxStops else { return }
            stops.append(stop)
        } else {
            stops = [stop]
        }
        replan()
        if shouldFocus { look(at: coordinate) }
    }

    func removeStop(_ id: Stop.ID) {
        if trackName != nil { return clear() }
        stops.removeAll { $0.id == id }
        replan()
    }

    func moveStops(from: IndexSet, to: Int) {
        guard trackName == nil else { return }
        stops.move(fromOffsets: from, toOffset: to)
        replan()
    }

    func undo() {
        if trackName != nil { return clear() }
        if !stops.isEmpty { stops.removeLast(); replan() }
    }

    func reverse() {
        if trackName != nil, let old = preview {
            preview = Route(Array(old.points.reversed()))
            stops.reverse()
        } else {
            stops.reverse()
            replan()
        }
    }

    func clear() {
        planTask?.cancel()
        stops = []
        preview = nil
        trackName = nil
        isPlanning = false
        straightLegs = 0
    }

    /// Opens a saved route.
    func load(_ newStops: [Stop]) {
        clear()
        mode = .route
        stops = Array(newStops.prefix(Self.maxStops))
        replan()
        fit(stops.map(\.coordinate))
    }

    /// Opens a recorded track and follows it exactly, without asking for directions.
    func load(track points: [CLLocationCoordinate2D], name: String) {
        guard let route = Route(points), let first = points.first, let last = points.last else { return }
        clear()
        mode = .route
        stops = [Stop(first, name: "Start"), Stop(last, name: "End")]
        preview = route
        trackName = name
        fit(points)
    }

    /// Call when the pace changes: driving uses roads, everything else uses paths.
    func use(_ newTransport: MKDirectionsTransportType) {
        guard newTransport != transport else { return }
        transport = newTransport
        if trackName == nil { replan() }
    }

    // MARK: Camera

    func look(at coordinate: CLLocationCoordinate2D, metres: Double = 1200) {
        focus = Focus(region: MKCoordinateRegion(center: coordinate, latitudinalMeters: metres, longitudinalMeters: metres))
    }

    func fit(_ coordinates: [CLLocationCoordinate2D]) {
        guard !coordinates.isEmpty else { return }
        let rect = coordinates.reduce(MKMapRect.null) {
            $0.union(MKMapRect(origin: MKMapPoint($1), size: MKMapSize(width: 0, height: 0)))
        }
        var region = MKCoordinateRegion(rect)
        region.span.latitudeDelta = min(150, max(0.005, region.span.latitudeDelta * 1.6))
        region.span.longitudeDelta = min(300, max(0.005, region.span.longitudeDelta * 1.6))
        focus = Focus(region: region)
    }

    // MARK: Private

    private func modeChanged() {
        if mode != .route {
            if trackName != nil { clear() }
            stops = Array(stops.suffix(1))
        }
        replan()
    }

    private func replan() {
        planTask?.cancel()
        preview = nil
        straightLegs = 0
        guard mode == .route, stops.count >= 2 else {
            isPlanning = false
            return
        }
        isPlanning = true
        let points = stops.map(\.coordinate), transport = transport
        planTask = Task { [weak self] in
            // Waits for a pause in tapping, so Apple Maps isn't asked for every intermediate route.
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
            let plan = await Directions.plan(points, by: transport)
            guard !Task.isCancelled, let self else { return }
            self.preview = plan.route
            self.marks = plan.marks
            self.applyWaits()
            self.straightLegs = plan.straightLegs
            self.isPlanning = false
        }
    }
}

enum Directions {
    /// Joins the stops along real paths or roads, using a straight line where Apple Maps has no directions.
    static func plan(_ stops: [CLLocationCoordinate2D], by transport: MKDirectionsTransportType) async -> (route: Route?, straightLegs: Int, marks: [Double]) {
        var points: [CLLocationCoordinate2D] = []
        var straight = 0
        var marks = [0.0]
        for (from, to) in zip(stops, stops.dropFirst()) {
            if Task.isCancelled { break }
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
            request.transportType = transport
            if let line = try? await MKDirections(request: request).calculate().routes.first?.polyline {
                var leg = [CLLocationCoordinate2D](repeating: .init(), count: line.pointCount)
                line.getCoordinates(&leg, range: NSRange(location: 0, length: line.pointCount))
                points += leg
            } else {
                points += [from, to]
                straight += 1
            }
            marks.append(Route(points)?.length ?? 0)
        }
        return (Route(points), straight, marks)
    }
}
