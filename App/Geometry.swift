import CoreLocation
import Foundation

enum Geometry {
    static let earthRadius = 6_371_000.0

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Direction from `a` to `b` in degrees clockwise from north, 0..<360.
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let east = sin(dLon) * cos(lat2)
        let north = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func offset(_ c: CLLocationCoordinate2D, east: Double, north: Double) -> CLLocationCoordinate2D {
        let latitude = min(89.9, max(-89.9, c.latitude + north / earthRadius * 180 / .pi))
        let scale = max(0.001, cos(c.latitude * .pi / 180))
        let longitude = c.longitude + east / (earthRadius * scale) * 180 / .pi
        return CLLocationCoordinate2D(latitude: latitude, longitude: wrap(longitude))
    }

    static func wrap(_ longitude: Double) -> Double {
        var value = (longitude + 180).truncatingRemainder(dividingBy: 360)
        if value < 0 { value += 360 }
        return value - 180
    }

    /// The point a fraction `t` of the way from `a` to `b`, going the short way across the date line.
    static func between(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ t: Double) -> CLLocationCoordinate2D {
        let dLon = wrap(b.longitude - a.longitude)
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                      longitude: wrap(a.longitude + dLon * t))
    }
}

/// A path you can ask "where am I after N metres?"
struct Route {
    let points: [CLLocationCoordinate2D]
    private let cumulative: [Double]

    var length: Double { cumulative.last ?? 0 }

    init?(_ raw: [CLLocationCoordinate2D]) {
        var points: [CLLocationCoordinate2D] = []
        var cumulative: [Double] = []
        for point in raw {
            if let last = points.last, let total = cumulative.last {
                let step = Geometry.distance(last, point)
                if step < 0.01 { continue }
                cumulative.append(total + step)
            } else {
                cumulative.append(0)
            }
            points.append(point)
        }
        guard points.count >= 2 else { return nil }
        self.points = points
        self.cumulative = cumulative
    }

    func position(at metres: Double) -> CLLocationCoordinate2D {
        if metres <= 0 { return points[0] }
        if metres >= length { return points[points.count - 1] }
        var low = 0, high = cumulative.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if cumulative[middle] <= metres { low = middle } else { high = middle }
        }
        let t = (metres - cumulative[low]) / (cumulative[high] - cumulative[low])
        return Geometry.between(points[low], points[high], t)
    }
}

/// What happens at the end of a route.
enum RepeatMode: String, CaseIterable, Identifiable {
    case once, bounce, loop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .once: return "Once"
        case .bounce: return "Back and forth"
        case .loop: return "Loop"
        }
    }
    var icon: String {
        switch self {
        case .once: return "arrow.right.to.line"
        case .bounce: return "arrow.left.arrow.right"
        case .loop: return "repeat"
        }
    }
}

/// Someone travelling a route, one pass at a time. Apart from `seek`, nothing here ever makes the position jump.
///
/// A pass runs from one end of the route to the other. When looping, it also includes a straight closing leg
/// from the finish back to the start, so an open route still joins up.
struct Journey {
    let route: Route
    private(set) var mode: RepeatMode
    /// Whether this pass runs from the route's end to its start.
    private(set) var isReversed = false
    /// Metres covered in this pass.
    private(set) var done = 0.0
    /// Metres in this pass, including the closing leg if it has one.
    private(set) var passLength: Double
    private let closing: Double

    init(_ route: Route, mode: RepeatMode) {
        self.route = route
        self.mode = mode
        closing = Geometry.distance(route.points[route.points.count - 1], route.points[0])
        passLength = mode == .loop ? route.length + closing : route.length
    }

    var remaining: Double { max(0, passLength - done) }
    var progress: Double { min(1, max(0, done / passLength)) }
    var hasArrived: Bool { mode == .once && done >= passLength }

    var position: CLLocationCoordinate2D {
        if done <= route.length { return route.position(at: isReversed ? route.length - done : done) }
        let first = route.points[0], last = route.points[route.points.count - 1]
        let t = min(1, (done - route.length) / closing)
        return isReversed ? Geometry.between(first, last, t) : Geometry.between(last, first, t)
    }

    mutating func advance(_ metres: Double) {
        guard metres > 0, metres.isFinite else { return }
        if metres < remaining {
            done += metres
        } else if mode == .once {
            done = passLength
        } else {
            var left = metres - remaining
            beginNextPass()
            // Two whole passes always lead back to the same place and direction.
            left = left.truncatingRemainder(dividingBy: passLength * 2)
            if left >= passLength {
                left -= passLength
                beginNextPass()
            }
            done = left
        }
    }

    /// After arriving, sets off again from where we are. Otherwise does nothing.
    mutating func resume() { if hasArrived { beginNextPass() } }

    mutating func change(to newMode: RepeatMode) {
        mode = newMode
        // Someone already on the closing leg finishes it, because leaving it would be a jump.
        if newMode == .loop || done <= route.length { passLength = length(for: newMode) }
    }

    /// Jumps within the current pass, keeping the direction of travel.
    mutating func seek(to progress: Double) {
        guard progress.isFinite else { return }
        passLength = length(for: mode)
        done = min(1, max(0, progress)) * passLength
    }

    private func length(for mode: RepeatMode) -> Double {
        mode == .loop ? route.length + closing : route.length
    }

    private mutating func beginNextPass() {
        // The closing leg ends where this pass began. Without it we are at the far end, so turn back.
        let endedWhereItBegan = mode == .loop || passLength > route.length
        if !endedWhereItBegan { isReversed.toggle() }
        done = 0
        passLength = length(for: mode)
    }
}
