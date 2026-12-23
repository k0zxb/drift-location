import CoreLocation
import Foundation
import MapKit

enum Pace: String, CaseIterable, Identifiable {
    case walk, run, bike, drive
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .bike: return "bicycle"
        case .drive: return "car.fill"
        }
    }
    /// km/h
    var speed: Double {
        switch self {
        case .walk: return 5
        case .run: return 11
        case .bike: return 20
        case .drive: return 50
        }
    }
    var transport: MKDirectionsTransportType { self == .drive ? .automobile : .walking }
}

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

@MainActor
final class Simulator: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle, working(String), active, reconnecting, stopping
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var position: CLLocationCoordinate2D?
    @Published private(set) var reported: CLLocation?
    @Published private(set) var route: Route?
    @Published private(set) var travelled = 0.0
    @Published private(set) var isMoving = false
    @Published private(set) var hasPairing = PairingFile.existingPath != nil
    @Published private(set) var places: [Place] = []
    @Published var message: String?
    @Published var pace: Pace = .walk { didSet { speed = pace.speed } }
    @Published var speed = Pace.walk.speed
    @Published var repeats = false
    @Published var host = UserDefaults.standard.string(forKey: "host") ?? "10.7.0.1" {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }

    /// Joystick direction: x is east, y is north, length 0...1.
    var stick = CGVector.zero

    private let link = DeviceLink()
    private let locator = CLLocationManager()
    private var loop: Task<Void, Never>?
    private var needsPush = false
    private var drift = 1.0

    var isOn: Bool { status != .idle }

    /// True once iOS itself reports being where we asked.
    var isConfirmed: Bool {
        guard status == .active, let position, let reported else { return false }
        return Geometry.distance(position, reported.coordinate) < max(50, speed / 3.6 * 6)
    }

    override init() {
        super.init()
        locator.delegate = self
        locator.desiredAccuracy = kCLLocationAccuracyBest
        locator.pausesLocationUpdatesAutomatically = false
        if let data = UserDefaults.standard.data(forKey: "places"),
           let saved = try? JSONDecoder().decode([Place].self, from: data) {
            places = saved
        }
    }

    // MARK: Actions

    func askForLocation() {
        locator.requestWhenInUseAuthorization()
        locator.startUpdatingLocation()
    }

    func teleport(to coordinate: CLLocationCoordinate2D) {
        cancelRoute()
        position = coordinate
        begin()
    }

    /// The joystick starts from the current simulated spot, or the real one if nothing is running.
    func enableJoystick(startingAt fallback: CLLocationCoordinate2D?) {
        guard !isOn else { return }
        guard let start = fallback ?? reported?.coordinate else {
            message = "Tap the map to choose a starting point first."
            return
        }
        teleport(to: start)
    }

    func start(route: Route) {
        self.route = route
        travelled = 0
        isMoving = true
        position = route.points[0]
        begin()
    }

    func togglePause() { if route != nil { isMoving.toggle() } }

    func cancelRoute() {
        route = nil
        isMoving = false
        travelled = 0
    }

    func stop() {
        guard isOn, status != .stopping else { return }
        loop?.cancel()
        loop = nil
        cancelRoute()
        stick = .zero
        status = .stopping
        Task {
            do {
                try await link.clear()
            } catch {
                message = "The reset may not have gone through. If your location stays wrong, restart the iPhone. \(error.localizedDescription)"
            }
            finish()
        }
    }

    func importPairing(_ url: URL) {
        do {
            try PairingFile.install(from: url)
            hasPairing = true
            message = "Pairing file imported."
        } catch {
            message = error.localizedDescription
        }
    }

    func removePairing() {
        do { try PairingFile.remove() } catch { message = error.localizedDescription }
        hasPairing = PairingFile.existingPath != nil
    }

    func save(_ coordinate: CLLocationCoordinate2D, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let label = trimmed.isEmpty
            ? String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude) : trimmed
        places.insert(Place(name: label, latitude: coordinate.latitude, longitude: coordinate.longitude), at: 0)
        persistPlaces()
    }

    func deletePlaces(_ offsets: IndexSet) {
        for index in offsets.sorted(by: >) { places.remove(at: index) }
        persistPlaces()
    }

    // MARK: Loop

    private func begin() {
        guard hasPairing else {
            cancelRoute()
            position = nil
            message = LinkError.noPairing.localizedDescription
            return
        }
        guard status != .stopping else { return }
        needsPush = true
        guard loop == nil else { return }
        status = .working("Connecting…")
        // A live location session is what lets iOS keep the app running in the background.
        locator.allowsBackgroundLocationUpdates = true
        locator.showsBackgroundLocationIndicator = true
        askForLocation()
        loop = Task { [weak self] in await self?.runLoop() }
    }

    private func runLoop() async {
        let clock = ContinuousClock()
        var last = clock.now
        var lastPush = clock.now
        var everConnected = false
        var failures = 0

        while !Task.isCancelled {
            let now = clock.now
            // Capped so a pause in the app doesn't become a jump on the map.
            let elapsed = min(2, (now - last) / .seconds(1))
            last = now
            if everConnected && advance(elapsed) { needsPush = true }

            if let target = position, needsPush || now - lastPush > .seconds(4) {
                needsPush = false
                do {
                    try await link.set(target, host: host) { [weak self] stage in
                        Task { @MainActor in
                            guard let self, case .working = self.status else { return }
                            self.status = .working(stage)
                        }
                    }
                    if Task.isCancelled { return }
                    if !everConnected { last = clock.now }
                    everConnected = true
                    failures = 0
                    lastPush = clock.now
                    status = .active
                } catch {
                    if Task.isCancelled { return }
                    failures += 1
                    if !everConnected || failures > 6 {
                        message = error.localizedDescription
                        loop = nil
                        cancelRoute()
                        finish()
                        return
                    }
                    status = .reconnecting
                    needsPush = true
                    try? await Task.sleep(for: .seconds(min(15, 1 << failures)))
                    last = clock.now
                    continue
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Moves `position` forward. Returns whether it changed.
    private func advance(_ seconds: Double) -> Bool {
        // People don't hold an exact speed, so wander gently around the chosen one.
        drift = min(1.1, max(0.9, drift + Double.random(in: -0.03...0.03)))
        let metres = speed / 3.6 * drift * seconds

        let push = min(1, hypot(stick.dx, stick.dy))
        if push > 0.08, let from = position {
            if route != nil { cancelRoute() } // Steering by hand takes over from a route.
            position = Geometry.offset(from, east: stick.dx * metres, north: stick.dy * metres)
            return true
        }

        guard isMoving, let route else { return false }
        travelled += metres
        if repeats {
            position = route.bouncing(at: travelled)
        } else {
            position = route.position(at: travelled)
            if travelled >= route.length {
                travelled = route.length
                isMoving = false
            }
        }
        return true
    }

    private func finish() {
        status = .idle
        position = nil
        needsPush = false
        locator.allowsBackgroundLocationUpdates = false
    }

    private func persistPlaces() {
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places")
    }

    // MARK: Directions

    /// Joins the stops along real paths or roads, using a straight line where Apple Maps has no directions.
    func plan(_ stops: [CLLocationCoordinate2D]) async -> (route: Route?, straightLegs: Int) {
        var points: [CLLocationCoordinate2D] = []
        var straight = 0
        for (from, to) in zip(stops, stops.dropFirst()) {
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
            request.transportType = pace.transport
            if let line = try? await MKDirections(request: request).calculate().routes.first?.polyline {
                var leg = [CLLocationCoordinate2D](repeating: .init(), count: line.pointCount)
                line.getCoordinates(&leg, range: NSRange(location: 0, length: line.pointCount))
                points += leg
            } else {
                points += [from, to]
                straight += 1
            }
        }
        return (Route(points), straight)
    }
}

extension Simulator: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in self.reported = latest }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
