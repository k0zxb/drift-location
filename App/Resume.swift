import CoreLocation
import Foundation

/// A simulation that ended without the user pressing Stop, so it can be continued.
struct Unfinished: Codable, Equatable {
    var date: Date
    var latitude: Double
    var longitude: Double
    var pace: String
    var speed: Double
    var name: String?
    /// Nil when there was no route.
    var leg: Leg?

    struct Leg: Codable, Equatable {
        var mode: String
        var done: Double
        var isReversed: Bool
        var waitLeft: Double
        var progress: Double
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// The route is written once when it starts. Only the small part changes as it goes.
enum Resume {
    private struct Path: Codable {
        var points: [[Double]]
        var waits: [Wait]
    }

    private static func file(_ name: String) -> URL? { try? Storage.folder("Resume").appending(path: name) }

    static func write(_ route: Route) {
        guard let url = file("route.json") else { return }
        let path = Path(points: route.points.map { [$0.latitude, $0.longitude] }, waits: route.waits)
        try? JSONEncoder().encode(path).write(to: url, options: .atomic)
    }

    static func write(_ state: Unfinished) {
        guard let url = file("state.json") else { return }
        try? JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    static func clear() {
        if let url = file("state.json") { try? FileManager.default.removeItem(at: url) }
    }

    /// Nothing older than a day is offered.
    static func read() -> Unfinished? {
        guard let url = file("state.json"), let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(Unfinished.self, from: data),
              CLLocationCoordinate2DIsValid(state.coordinate),
              abs(state.date.timeIntervalSinceNow) < 86_400 else { return nil }
        return state
    }

    static func readRoute() -> Route? {
        guard let url = file("route.json"), let data = try? Data(contentsOf: url),
              let path = try? JSONDecoder().decode(Path.self, from: data) else { return nil }
        let points = path.points.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        guard points.count == path.points.count, points.allSatisfy(CLLocationCoordinate2DIsValid) else { return nil }
        var route = Route(points)
        route?.waits = path.waits
        return route
    }
}
