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

/// A pause at one spot along a route.
struct Wait: Codable, Equatable {
    /// From the start of the route.
    var metres: Double
    var seconds: Double
}

/// A path you can ask "where am I after N metres?"
struct Route {
    let points: [CLLocationCoordinate2D]
    var waits: [Wait] = []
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

    /// Seconds left to wait at the current stop. Nothing moves until it reaches zero.
    private(set) var waitLeft = 0.0

    init(_ route: Route, mode: RepeatMode) {
        self.route = route
        self.mode = mode
        closing = Geometry.distance(route.points[route.points.count - 1], route.points[0])
        passLength = mode == .loop ? route.length + closing : route.length
    }

    /// Picks up a journey that was interrupted.
    init(_ route: Route, mode: RepeatMode, done: Double, isReversed: Bool, waitLeft: Double) {
        self.init(route, mode: mode)
        self.isReversed = isReversed
        self.done = done.isFinite ? min(passLength, max(0, done)) : 0
        self.waitLeft = waitLeft.isFinite ? max(0, waitLeft) : 0
    }

    var remaining: Double { max(0, passLength - done) }
    var progress: Double { min(1, max(0, done / passLength)) }
    var hasArrived: Bool { mode == .once && done >= passLength }

    var position: CLLocationCoordinate2D { position(at: done) }

    /// Where this pass is after `metres`.
    private func position(at metres: Double) -> CLLocationCoordinate2D {
        if metres <= route.length { return route.position(at: isReversed ? route.length - metres : metres) }
        let first = route.points[0], last = route.points[route.points.count - 1]
        let t = min(1, (metres - route.length) / closing)
        return isReversed ? Geometry.between(first, last, t) : Geometry.between(last, first, t)
    }

    // MARK: Waits

    /// Two spots this close, in metres, are the same stop.
    private static let sameSpot = 0.05

    /// How far into this pass a wait is.
    private func place(of wait: Wait) -> Double { isReversed ? route.length - wait.metres : wait.metres }

    /// Waits still to come in this pass. One at the very end belongs to the next pass.
    private var waitsAhead: [(at: Double, seconds: Double)] {
        route.waits.map { (at: place(of: $0), seconds: $0.seconds) }
            .filter { $0.seconds > 0 && $0.at > done + Self.sameSpot && $0.at < passLength - Self.sameSpot }
    }

    /// Seconds of waiting left in this pass, including the current stop.
    var waitingAhead: Double { waitLeft + waitsAhead.reduce(0) { $0 + $1.seconds } }

    /// Metres to the next place where we must stand still or turn round.
    var nextHalt: Double {
        let end = mode == .loop && closing < 1 ? Double.infinity : remaining
        return min(end, waitsAhead.map { $0.at - done }.min() ?? .infinity)
    }

    /// Travels, pausing at every stop that has a wait.
    mutating func travel(_ metres: Double, seconds: Double) {
        if waitLeft > 0 {
            waitLeft = max(0, waitLeft - max(0, seconds))
            return
        }
        guard metres > 0, metres.isFinite else { return }
        if let next = waitsAhead.min(by: { $0.at < $1.at }), next.at - done <= metres {
            done = next.at
            waitLeft = next.seconds
            return
        }
        let endsPass = mode != .once && metres >= remaining
        advance(metres)
        guard endsPass else { return }
        // We are where a pass begins. In a closed loop, the route's end is the same spot.
        let isClosed = mode == .loop && closing < 1
        let here = route.waits.filter {
            place(of: $0) <= Self.sameSpot || (isClosed && place(of: $0) >= route.length - Self.sameSpot)
        }
        if let wait = here.map(\.seconds).max(), wait > 0 {
            done = 0
            waitLeft = wait
        }
    }

    mutating func skipWait() { waitLeft = 0 }

    // MARK: Turns

    /// How sharply the path turns `ahead` metres from here, in degrees. 0 is straight on.
    func turn(ahead: Double) -> Double {
        let spot = done + ahead, reach = 10.0
        guard spot - reach >= 0, spot + reach <= passLength else { return 0 }
        let before = position(at: spot - reach), here = position(at: spot), after = position(at: spot + reach)
        guard Geometry.distance(before, here) > 1, Geometry.distance(here, after) > 1 else { return 180 }
        return abs(Geometry.wrap(Geometry.bearing(here, after) - Geometry.bearing(before, here)))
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
        waitLeft = 0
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

/// Drives the way people do: speeds up gradually, slows down for turns and stops at some junctions.
struct Driver {
    /// Metres per second.
    private(set) var velocity = 0.0
    /// Seconds left at a red light.
    private(set) var lightLeft = 0.0
    private var lightIn = 600.0

    private static let braking = 2.5, pulling = 2.0, crawl = 1.5

    /// On average, a light this long comes up once in this many metres. Used for the arrival estimate.
    static func lightSeconds(over metres: Double) -> Double { metres / 900 * 20 }

    /// How far to go in the next `seconds`. `cruise` is the speed on an open road, in metres per second.
    mutating func metres(along journey: Journey, cruise: Double, seconds: Double,
                         random: (ClosedRange<Double>) -> Double = { .random(in: $0) }) -> Double {
        if journey.waitLeft > 0 {
            velocity = 0
            return 0
        }
        if lightLeft > 0 {
            velocity = 0
            lightLeft = max(0, lightLeft - seconds)
            return 0
        }
        var limit = cruise
        func slow(to speed: Double, in distance: Double) {
            limit = min(limit, (speed * speed + 2 * Self.braking * max(0, distance)).squareRoot())
        }
        slow(to: 0, in: lightIn)
        slow(to: 0, in: journey.nextHalt)
        let horizon = min(400, cruise * cruise / (2 * Self.braking)) + 8
        for ahead in stride(from: 0, through: horizon, by: 4) {
            let turn = journey.turn(ahead: ahead)
            if turn > 25 { slow(to: max(2.5, 13 - turn * 0.095), in: ahead - 4) }
        }
        velocity = max(min(Self.crawl, cruise), min(limit, velocity + Self.pulling * seconds))
        let metres = velocity * seconds
        guard metres >= lightIn else {
            lightIn -= metres
            return metres
        }
        let toLight = lightIn
        velocity = 0
        lightIn = random(400...1400)
        lightLeft = random(6...34)
        return toLight
    }
}
