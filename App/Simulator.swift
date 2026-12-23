import CoreLocation
import Foundation
import MapKit
import SwiftUI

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
    var verb: String {
        switch self {
        case .walk: return "Walking"
        case .run: return "Running"
        case .bike: return "Cycling"
        case .drive: return "Driving"
        }
    }
    var transport: MKDirectionsTransportType { self == .drive ? .automobile : .walking }
}

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    /// Seconds to wait here when it is a stop on a route.
    var wait: Double?
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

struct SavedRoute: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var stops: [Place]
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
    /// Metres covered in the current pass of the route.
    @Published private(set) var travelled = 0.0
    /// Degrees clockwise from north, nil when not moving.
    @Published private(set) var heading: Double?
    /// Whether a route is running. Paused and finished routes are not moving.
    @Published private(set) var isMoving = false
    @Published private(set) var hasPairing = PairingFile.existingPath != nil
    @Published private(set) var places: [Place] = Saved.places("places")
    @Published private(set) var recents: [Place] = Saved.places("recents")
    @Published private(set) var savedRoutes: [SavedRoute] = Saved.routes()
    @Published var message: String? { didSet { if message == nil { offersCheck = false } } }
    /// Whether the message is about the connection, so the check for problems can help.
    @Published private(set) var offersCheck = false
    /// A simulation that was cut off. Offered until it is continued or dismissed.
    @Published private(set) var unfinished: Unfinished?
    @Published var pace: Pace = Saved.pace {
        didSet {
            UserDefaults.standard.set(pace.rawValue, forKey: "pace")
            speed = pace.speed
        }
    }
    /// km/h
    @Published var speed: Double = Saved.speed {
        didSet { UserDefaults.standard.set(speed, forKey: "speed") }
    }
    @Published var variesSpeed: Bool = Saved.variesSpeed {
        didSet { UserDefaults.standard.set(variesSpeed, forKey: "variesSpeed") }
    }
    @Published var realisticDriving: Bool = Saved.realisticDriving {
        didSet { UserDefaults.standard.set(realisticDriving, forKey: "realisticDriving") }
    }
    @Published var repeatMode: RepeatMode = Saved.repeatMode {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
            journey?.change(to: repeatMode)
        }
    }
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
    /// Where we are along `route`. Set and cleared together with it.
    private var journey: Journey?
    private var driver = Driver()
    /// Where the route leads, for the Lock Screen and the arrival alert.
    private var destination: String?
    private let card = LiveCard()
    private var savedAt = Date.distantPast
    /// The Lock Screen card is drawn in the theme's colour.
    var accent = RGB(0, 0.47, 0.49) { didSet { if accent != oldValue { updateCard() } } }
    #if DEBUG
    private var isDemo = false
    #endif

    var isOn: Bool { status != .idle }

    /// True once iOS itself reports being where we asked.
    var isConfirmed: Bool {
        #if DEBUG
        if isDemo { return status == .active }
        #endif
        guard status == .active, let position, let reported else { return false }
        return Geometry.distance(position, reported.coordinate) < max(50, speed / 3.6 * 6)
    }

    /// 0...1 within the current pass of the route.
    var progress: Double { journey?.progress ?? 0 }

    /// Metres in the current pass. Longer than the route when looping an open one, because it includes the way back to the start.
    var passLength: Double { journey?.passLength ?? 0 }

    /// Whether the current pass runs from the end of the route to its start.
    var isReturning: Bool { journey?.isReversed ?? false }

    /// What is left of the current pass, including waits. Nil without a route.
    var remaining: (metres: Double, seconds: Double)? {
        guard let journey else { return nil }
        return (metres: journey.remaining, seconds: travelTime(journey.remaining) + journey.waitingAhead)
    }

    /// Seconds left to wait at the current stop.
    var waitLeft: Double { journey?.waitLeft ?? 0 }

    var drivesRealistically: Bool { pace == .drive && realisticDriving }

    /// An estimate: with realistic driving, red lights are random.
    func travelTime(_ metres: Double) -> Double {
        metres / (max(0.1, speed) / 3.6) + (drivesRealistically ? Driver.lightSeconds(over: metres) : 0)
    }

    override init() {
        super.init()
        locator.delegate = self
        locator.desiredAccuracy = kCLLocationAccuracyBest
        locator.pausesLocationUpdatesAutomatically = false
        unfinished = Resume.read()
        DriftRemote.perform = { [weak self] in self?.remote($0) }
    }

    /// A button on the Lock Screen.
    private func remote(_ action: String) {
        switch action {
        case "pause" where isMoving, "resume" where !isMoving: togglePause()
        case "skip": skipWait()
        case "stop": stop()
        default: break
        }
    }

    // MARK: Actions

    func askForLocation() {
        locator.requestWhenInUseAuthorization()
        locator.startUpdatingLocation()
    }

    func teleport(to coordinate: CLLocationCoordinate2D) {
        jump(to: coordinate)
        if isOn && status != .stopping { addRecent(coordinate, name: "") }
    }

    /// The joystick starts from the current simulated spot, or the real one if nothing is running.
    func enableJoystick(startingAt fallback: CLLocationCoordinate2D?) {
        guard !isOn else { return }
        guard let start = fallback ?? reported?.coordinate else {
            message = "Tap the map to choose a starting point first."
            return
        }
        jump(to: start)
    }

    func start(route: Route, to name: String? = nil) {
        follow(route)
        destination = name
        Resume.write(route)
        begin()
    }

    func skipWait() {
        journey?.skipWait()
        updateCard()
    }

    /// Carries on from where the last simulation was cut off.
    func continueUnfinished() {
        guard !isOn, let state = unfinished else { return }
        unfinished = nil
        if let pace = Pace(rawValue: state.pace) { self.pace = pace }
        speed = min(130, max(1, state.speed))
        guard let leg = state.leg, let route = Resume.readRoute() else {
            jump(to: state.coordinate)
            return
        }
        let mode = RepeatMode(rawValue: leg.mode) ?? .once
        repeatMode = mode
        follow(route)
        destination = state.name
        journey = Journey(route, mode: mode, done: leg.done, isReversed: leg.isReversed, waitLeft: leg.waitLeft)
        travelled = journey?.done ?? 0
        position = journey?.position
        begin()
    }

    func dismissUnfinished() {
        unfinished = nil
        Resume.clear()
    }

    /// Pauses or resumes the route. After arriving, it runs the route back the other way.
    func togglePause() {
        guard journey != nil else { return }
        if isMoving {
            isMoving = false
            heading = nil
        } else {
            journey?.resume()
            travelled = journey?.done ?? 0
            isMoving = true
        }
        driver = Driver()
        updateCard()
    }

    func seek(to progress: Double) {
        guard journey != nil else { return }
        journey?.seek(to: progress)
        travelled = journey?.done ?? 0
        position = journey?.position
        needsPush = true
        updateCard()
    }

    func cancelRoute() {
        route = nil
        journey = nil
        destination = nil
        isMoving = false
        travelled = 0
        heading = nil
    }

    func stop() {
        guard isOn, status != .stopping else { return }
        loop?.cancel()
        loop = nil
        cancelRoute()
        stick = .zero
        Resume.clear()
        #if DEBUG
        if isDemo {
            isDemo = false
            finish()
            return
        }
        #endif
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

    // MARK: Places and routes

    func save(_ coordinate: CLLocationCoordinate2D, name: String) {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        places.insert(Self.place(coordinate, name: name), at: 0)
        Saved.write(places, "places")
    }

    func renamePlace(_ id: UUID, to name: String) {
        let name = Self.trimmed(name)
        guard !name.isEmpty, let index = places.firstIndex(where: { $0.id == id }) else { return }
        places[index].name = name
        Saved.write(places, "places")
    }

    func movePlaces(from: IndexSet, to: Int) {
        places.move(fromOffsets: from, toOffset: to)
        Saved.write(places, "places")
    }

    func deletePlaces(_ offsets: IndexSet) {
        places.remove(atOffsets: offsets)
        Saved.write(places, "places")
    }

    /// An empty name means "unnamed": the spot keeps the name it already has here or in saved places.
    func addRecent(_ c: CLLocationCoordinate2D, name: String) {
        guard CLLocationCoordinate2DIsValid(c) else { return }
        let isHere: (Place) -> Bool = { Geometry.distance($0.coordinate, c) < 25 }

        var recent = Self.place(c, name: name)
        if recent.name == Self.label(c), let known = recents.first(where: isHere) ?? places.first(where: isHere) {
            recent.name = known.name
        }
        recents = Array(([recent] + recents.filter { !isHere($0) }).prefix(12))
        Saved.write(recents, "recents")
    }

    func clearRecents() {
        recents = []
        Saved.write(recents, "recents")
    }

    func saveRoute(_ stops: [Stop], name: String) {
        guard stops.count >= 2 else { return }
        let name = Self.trimmed(name)
        let saved = stops.enumerated().map { index, stop in
            Place(name: stop.name ?? "Stop \(index + 1)", latitude: stop.latitude, longitude: stop.longitude,
                  wait: stop.wait > 0 ? stop.wait : nil)
        }
        savedRoutes.insert(SavedRoute(name: name.isEmpty ? "Route \(savedRoutes.count + 1)" : name, stops: saved), at: 0)
        Saved.write(savedRoutes, "savedRoutes")
    }

    func deleteRoutes(_ offsets: IndexSet) {
        savedRoutes.remove(atOffsets: offsets)
        Saved.write(savedRoutes, "savedRoutes")
    }

    /// Reads a GPX file. Throws an error whose description can be shown as it is.
    func importTrack(_ url: URL) throws -> (name: String, points: [CLLocationCoordinate2D]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Checked before reading, so a huge file is never loaded into memory.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > GPX.maxBytes {
            throw GPXError.tooLarge
        }
        guard let data = try? Data(contentsOf: url) else { throw GPXError.unreadable }
        let track = try GPX.parse(data)
        return (track.name ?? url.deletingPathExtension().lastPathComponent, track.points)
    }

    private static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func label(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }

    /// Unnamed places are called by their coordinates.
    private static func place(_ c: CLLocationCoordinate2D, name: String) -> Place {
        let name = trimmed(name)
        return Place(name: name.isEmpty ? label(c) : name, latitude: c.latitude, longitude: c.longitude)
    }

    // MARK: Loop

    private func jump(to coordinate: CLLocationCoordinate2D) {
        cancelRoute()
        position = coordinate
        begin()
    }

    private func follow(_ route: Route) {
        self.route = route
        journey = Journey(route, mode: repeatMode)
        driver = Driver()
        travelled = 0
        heading = nil
        isMoving = true
        position = route.points[0]
    }

    private func begin() {
        #if DEBUG
        if isDemo { return }
        #endif
        guard hasPairing else {
            cancelRoute()
            position = nil
            message = LinkError.noPairing.localizedDescription
            return
        }
        guard status != .stopping else { return }
        needsPush = true
        unfinished = nil
        guard loop == nil else { return }
        status = .working("Connecting…")
        if Alerts.arrivalIsOn || Alerts.expiryIsOn { Task { await Alerts.ask() } }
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
                    updateCard()
                    saveProgress()
                } catch {
                    if Task.isCancelled { return }
                    failures += 1
                    if !everConnected || failures > 6 {
                        if everConnected { saveProgress(force: true) }
                        message = error.localizedDescription
                        offersCheck = true
                        loop = nil
                        cancelRoute()
                        finish()
                        unfinished = Resume.read()
                        return
                    }
                    status = .reconnecting
                    updateCard()
                    heading = nil
                    needsPush = true
                    try? await Task.sleep(for: .seconds(min(15, 1 << failures)))
                    last = clock.now
                    continue
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Moves `position` forward and updates `heading`. Returns whether the position changed.
    private func advance(_ seconds: Double) -> Bool {
        let before = position
        guard move(seconds) else {
            if heading != nil { heading = nil }
            return false
        }
        if route != nil && (!isMoving || waitLeft > 0) {
            heading = nil // Just arrived, or waiting at a stop.
        } else if let before, let position, Geometry.distance(before, position) > 0.001 {
            heading = Geometry.bearing(before, position)
        }
        return true
    }

    private func move(_ seconds: Double) -> Bool {
        // People don't hold an exact speed, so wander gently around the chosen one.
        drift = min(1.1, max(0.9, drift + Double.random(in: -0.03...0.03)))
        let metres = speed / 3.6 * (variesSpeed ? drift : 1) * seconds

        let push = min(1, hypot(stick.dx, stick.dy))
        if push > 0.08, let from = position {
            if route != nil { cancelRoute() } // Steering by hand takes over from a route.
            position = Geometry.offset(from, east: stick.dx * metres, north: stick.dy * metres)
            return true
        }

        guard isMoving, var next = journey else { return false }
        let cruise = metres / max(0.001, seconds)
        next.travel(drivesRealistically ? driver.metres(along: next, cruise: cruise, seconds: seconds) : metres, seconds: seconds)
        journey = next
        travelled = next.done
        position = next.position
        if next.hasArrived {
            isMoving = false
            #if DEBUG
            if isDemo { return true }
            #endif
            Alerts.arrived(at: next.isReversed ? nil : destination)
        }
        return true
    }

    // MARK: Lock Screen and resuming

    /// Every few seconds, so that being closed by iOS costs almost nothing.
    private func saveProgress(force: Bool = false) {
        guard let position, force || Date.now.timeIntervalSince(savedAt) > 5 else { return }
        savedAt = .now
        let leg = journey.map {
            Unfinished.Leg(mode: repeatMode.rawValue, done: $0.done, isReversed: $0.isReversed,
                           waitLeft: $0.waitLeft, progress: $0.progress)
        }
        Resume.write(Unfinished(date: .now, latitude: position.latitude, longitude: position.longitude,
                                pace: pace.rawValue, speed: speed, name: destination, leg: leg))
    }

    private func updateCard() {
        switch status {
        case .active, .reconnecting: if let state = cardState { card.show(state) }
        case .idle, .working, .stopping: break
        }
    }

    private var cardState: LiveCard.State? {
        guard position != nil else { return nil }
        let units = UserDefaults.standard.string(forKey: "units").flatMap(Units.init(rawValue:)) ?? .system
        var state = LiveCard.State(phase: .holding, title: "Location is simulated", detail: "Drift is keeping it there",
                                   icon: "location.fill", progress: nil, began: .now, ends: nil, accent: accent)
        if let journey, let remaining {
            state.icon = pace.icon
            state.progress = journey.progress
            state.detail = "\(units.distance(remaining.metres)) left, about \(Units.duration(remaining.seconds))"
            let goal = (journey.isReversed ? nil : destination).map { " to \($0)" } ?? ""
            if journey.hasArrived {
                state.phase = .arrived
                state.title = "Arrived"
                state.detail = "Staying here"
            } else if !isMoving {
                state.phase = .paused
                state.title = "Paused"
            } else if journey.waitLeft > 0 {
                state.phase = .waiting
                state.title = "Waiting at a stop"
                state.ends = .now.addingTimeInterval(journey.waitLeft)
            } else {
                state.phase = .moving
                state.title = "\(pace.verb)\(goal)"
                // Placed so that iOS draws the bar at today's progress and fills it by the arrival time.
                let left = max(1, remaining.seconds)
                let whole = left / max(0.001, 1 - journey.progress)
                state.began = .now.addingTimeInterval(left - whole)
                state.ends = .now.addingTimeInterval(left)
            }
        }
        if status == .reconnecting {
            state.phase = .reconnecting
            state.title = "Reconnecting…"
        }
        return state
    }

    // MARK: Checking the connection

    var locationPermission: CLAuthorizationStatus { locator.authorizationStatus }

    /// Goes through everything a real start does, without changing the location.
    func testConnection(onStage: @escaping @Sendable (String) -> Void) async throws {
        try await link.test(host: host, onStage: onStage)
    }

    private func finish() {
        status = .idle
        card.end()
        position = nil
        heading = nil
        needsPush = false
        locator.allowsBackgroundLocationUpdates = false
    }

    #if DEBUG
    /// Looks fully active and moves, without touching a device. Follows `route`, or walks north-east from `at`.
    func demo(route: Route?, at: CLLocationCoordinate2D) {
        guard !isOn || isDemo else { return }
        loop?.cancel()
        isDemo = true
        if let route {
            stick = .zero
            follow(route)
        } else {
            cancelRoute()
            position = at
            stick = CGVector(dx: 0.7, dy: 0.7)
        }
        status = .active
        updateCard()
        loop = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                _ = self.advance(0.5)
                self.updateCard()
            }
        }
    }

    var demoCard: LiveCard.State? { cardState }
    func demo(unfinished: Unfinished) { self.unfinished = unfinished }
    func demoFailure(_ text: String) {
        message = text
        offersCheck = true
    }
    #endif
}

extension Simulator: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in self.reported = latest }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// What the simulator remembers between launches. Anything unreadable falls back to a default.
private enum Saved {
    private static var store: UserDefaults { .standard }

    static var pace: Pace { store.string(forKey: "pace").flatMap(Pace.init(rawValue:)) ?? .walk }
    static var repeatMode: RepeatMode { store.string(forKey: "repeatMode").flatMap(RepeatMode.init(rawValue:)) ?? .once }
    static var realisticDriving: Bool { store.object(forKey: "realisticDriving") as? Bool ?? true }
    static var variesSpeed: Bool { store.object(forKey: "variesSpeed") as? Bool ?? true }
    static var speed: Double {
        guard let speed = store.object(forKey: "speed") as? Double, (1...130).contains(speed) else { return pace.speed }
        return speed
    }

    static func places(_ key: String) -> [Place] { read(key).filter(isUsable) }
    static func routes() -> [SavedRoute] {
        let routes: [SavedRoute] = read("savedRoutes")
        return routes.filter { $0.stops.count >= 2 && $0.stops.allSatisfy(isUsable) }
    }

    static func write<T: Encodable>(_ list: [T], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { store.set(data, forKey: key) }
    }

    /// Skips damaged entries, so one of them doesn't lose the whole list.
    private static func read<T: Decodable>(_ key: String) -> [T] {
        guard let data = store.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry<T>].self, from: data) else { return [] }
        return entries.compactMap(\.value)
    }

    private struct Entry<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private static func isUsable(_ place: Place) -> Bool { CLLocationCoordinate2DIsValid(place.coordinate) }
}
