#if DEBUG
import CoreLocation

/// Puts the app in a known state for the build's screenshots: launch with `-demo <name>`.
@MainActor
enum Demo {
    private static let start = CLLocationCoordinate2D(latitude: 51.5007, longitude: -0.1246)
    private static let path: [CLLocationCoordinate2D] = [
        start,
        .init(latitude: 51.5030, longitude: -0.1235),
        .init(latitude: 51.5063, longitude: -0.1224),
        .init(latitude: 51.5074, longitude: -0.1278),
        .init(latitude: 51.5045, longitude: -0.1300),
        .init(latitude: 51.5014, longitude: -0.1293),
    ]

    static func apply(_ name: String, sim: Simulator, planner: Planner) {
        planner.look(at: path[3], metres: 1800)
        switch name {
        case "pin", "savePlace":
            planner.place(path[3], name: "Trafalgar Square", focus: true)
        case "route":
            planner.load([Stop(start, name: "Westminster Bridge"), Stop(path[3], name: "Trafalgar Square"),
                          Stop(path[5], name: "St James's Park")])
        case "live":
            planner.mode = .route
            sim.demo(route: Route(path), at: start)
            sim.seek(to: 0.35)
            planner.fit(path)
        case "joystick":
            planner.mode = .joystick
            sim.demo(route: nil, at: path[3])
        case "places":
            if sim.places.isEmpty {
                sim.save(start, name: "Westminster Bridge")
                sim.save(path[3], name: "Trafalgar Square")
                sim.saveRoute([Stop(start), Stop(path[3])], name: "Lunch walk")
            }
        case "error":
            sim.message = "Couldn't reach the tunnel. Open WireGuard, switch on the Drift tunnel, then try again."
        default:
            break
        }
    }
}
#endif
