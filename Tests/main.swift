// Run with: swiftc App/Geometry.swift App/GPX.swift Tests/main.swift -o /tmp/tests && /tmp/tests
import CoreLocation
import Foundation

func expect(_ condition: Bool, _ name: String) {
    print(condition ? "pass  \(name)" : "FAIL  \(name)")
    if !condition { exit(1) }
}
func at(_ latitude: Double, _ longitude: Double) -> CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

// MARK: Geometry

expect(near(Geometry.distance(at(0, 0), at(0, 1)), 111_195, 5), "one degree at the equator")

let start = at(51.5, -0.12)
let moved = Geometry.offset(start, east: 30, north: 40)
expect(near(Geometry.distance(start, moved), 50, 0.05), "offset covers the right distance")
expect(moved.latitude > start.latitude && moved.longitude > start.longitude, "offset goes north-east")
expect(near(Geometry.offset(at(0, 179.9999), east: 100, north: 0).longitude, -179.9992, 0.0002), "offset wraps at the date line")

let directions: [(east: Double, north: Double, degrees: Double)] = [
    (0, 100, 0), (100, 100, 45), (100, 0, 90), (0, -100, 180), (-100, 0, 270), (-100, 100, 315),
]
for direction in directions {
    let to = Geometry.offset(start, east: direction.east, north: direction.north)
    let bearing = Geometry.bearing(start, to)
    let error = abs(Geometry.wrap(bearing - direction.degrees))
    expect(error < 0.1 && bearing >= 0 && bearing < 360, "bearing \(Int(direction.degrees))")
}
expect(near(Geometry.bearing(at(0, 179.99), at(0, -179.99)), 90, 0.01), "bearing crosses the date line the short way")

// MARK: Route

expect(Route([]) == nil && Route([start]) == nil, "one point is not a route")
expect(Route([start, start]) == nil, "duplicate points are not a route")

let corner = Geometry.offset(start, east: 0, north: 100)
let end = Geometry.offset(corner, east: 100, north: 0)
let route = Route([start, corner, corner, end])!
expect(near(route.length, 200, 0.2), "route length")
expect(Geometry.distance(route.position(at: 100), corner) < 0.2, "halfway is the corner")
expect(Geometry.distance(route.position(at: 9999), end) < 0.01, "stops at the end")
expect(Geometry.distance(route.position(at: -5), start) < 0.01, "clamps at the start")

// Walking 5 km/h for 60 seconds at two updates a second covers about 83 m, in steps of about 0.7 m.
var previous = route.position(at: 0), total = 0.0, largest = 0.0
for tick in 1...120 {
    let next = route.position(at: Double(tick) * 0.5 * 5 / 3.6)
    let step = Geometry.distance(previous, next)
    total += step; largest = max(largest, step); previous = next
}
expect(near(total, 83.3, 0.5) && largest < 0.75, "walking is smooth and at the right speed")

let dateLine = Route([at(0, 179.99), at(0, -179.99)])!
expect(abs(dateLine.position(at: dateLine.length / 2).longitude) > 179.9, "route crosses the date line the short way")

// MARK: Journey

/// An open L, a closed square, and a square whose ends are 10 m apart.
let square = Route([start, corner, end, Geometry.offset(start, east: 100, north: 0), start])!
let nearlyClosed = Route([start, corner, end, Geometry.offset(start, east: 100, north: 0), Geometry.offset(start, east: 10, north: 0)])!
let shapes: [(name: String, route: Route)] = [("open", route), ("closed", square), ("nearly closed", nearlyClosed), ("date line", dateLine)]

func gap(_ a: Journey, _ b: Journey) -> Double { Geometry.distance(a.position, b.position) }

/// Progress, remaining distance and position must always tell the same story.
func agrees(_ journey: Journey) -> Bool {
    guard journey.done >= 0, journey.done <= journey.passLength else { return false }
    guard near(journey.progress, journey.done / journey.passLength, 1e-9) else { return false }
    return near(journey.remaining, journey.passLength * (1 - journey.progress), 1e-6)
}

/// Travels in equal steps and returns the biggest move seen, or nil if the numbers ever disagree.
func biggestStep(_ journey: inout Journey, metres: Double, count: Int) -> Double? {
    var biggest = 0.0
    for _ in 0..<count {
        let before = journey
        journey.advance(metres)
        guard agrees(journey) else { return nil }
        biggest = max(biggest, gap(before, journey))
    }
    return biggest
}

var once = Journey(route, mode: .once)
expect(once.progress == 0 && !once.hasArrived && Geometry.distance(once.position, start) < 0.01, "once: begins at the start")
once.advance(100)
expect(near(once.progress, 0.5, 0.001) && near(once.remaining, 100, 0.2), "once: halfway")
once.advance(5000)
expect(once.hasArrived && once.progress == 1 && once.remaining == 0, "once: arrives")
expect(Geometry.distance(once.position, end) < 0.01, "once: arrives at the end")
once.advance(50)
expect(once.hasArrived && Geometry.distance(once.position, end) < 0.01, "once: stays at the end")

var again = once
again.resume()
expect(gap(once, again) < 0.001 && again.progress == 0 && again.isReversed, "once: resuming turns back without a jump")
again.advance(100)
expect(Geometry.distance(again.position, corner) < 0.2 && near(again.progress, 0.5, 0.001), "once: runs the route back")
let midway = again
again.resume()
expect(gap(midway, again) == 0 && again.progress == midway.progress, "resuming mid-route changes nothing")
again.advance(5000)
expect(again.hasArrived && Geometry.distance(again.position, start) < 0.01, "once: the way back ends at the start")

var rewound = once
rewound.seek(to: 0.25)
expect(!rewound.hasArrived && Geometry.distance(rewound.position, route.position(at: route.length / 4)) < 0.01, "once: seek after arriving")
rewound.resume()
expect(near(rewound.progress, 0.25, 1e-9) && !rewound.isReversed, "once: carries on after seeking back")

var bounce = Journey(route, mode: .bounce)
bounce.advance(route.length + 10)
expect(bounce.isReversed && near(bounce.done, 10, 0.001) && near(Geometry.distance(bounce.position, end), 10, 0.05), "bounce: turns back at the end")
bounce.advance(route.length)
expect(!bounce.isReversed && near(Geometry.distance(bounce.position, start), 10, 0.05), "bounce: turns again at the start")

var loop = Journey(route, mode: .loop)
let closing = Geometry.distance(end, start)
expect(near(loop.passLength, route.length + closing, 0.001), "loop: an open route gets a closing leg")
loop.advance(route.length + closing / 2)
expect(Geometry.distance(loop.position, Geometry.between(end, start, 0.5)) < 0.01, "loop: walks the closing leg")
loop.advance(closing / 2 + 5)
expect(!loop.isReversed && near(loop.done, 5, 0.001) && near(Geometry.distance(loop.position, start), 5, 0.05), "loop: starts over")
expect(near(Journey(square, mode: .loop).passLength, square.length, 0.001), "loop: a closed route needs no closing leg")

for shape in shapes {
    for mode in RepeatMode.allCases {
        let label = "\(shape.name), \(mode.rawValue)"
        for metres in [0.7, 3.7, 18.1, 72.3] {
            var journey = Journey(shape.route, mode: mode)
            let count = Int(shape.route.length * 4 / metres) + 10
            guard let biggest = biggestStep(&journey, metres: metres, count: count) else {
                expect(false, "\(label): numbers agree at \(metres) m steps")
                break
            }
            expect(biggest <= metres * 1.001 + 0.001, "\(label): no jump at \(metres) m steps")
            expect(journey.hasArrived == (mode == .once), "\(label): only once arrives")
        }

        // Seeking
        for reversed in [false, true] {
            for target in [0, 0.1, 0.5, 0.95, 1] {
                var journey = Journey(shape.route, mode: .bounce)
                if reversed { journey.advance(shape.route.length + 1) }
                journey.change(to: mode)
                journey.seek(to: target)
                expect(near(journey.progress, target, 1e-9) && agrees(journey) && journey.isReversed == reversed,
                       "\(label): seek to \(target)\(reversed ? " on the way back" : "")")
                let before = journey
                journey.advance(2)
                expect(gap(before, journey) < 2.01, "\(label): carries on smoothly from \(target)")
            }
        }
        var clamped = Journey(shape.route, mode: mode)
        clamped.seek(to: 7)
        expect(clamped.progress == 1, "\(label): seek clamps high")
        clamped.seek(to: -.infinity)
        clamped.seek(to: .nan)
        expect(clamped.progress == 1, "\(label): seek ignores nonsense")
        clamped.seek(to: -7)
        expect(clamped.progress == 0, "\(label): seek clamps low")
    }

    // Switching mode anywhere, in either direction, including on the closing leg.
    var smooth = true
    for from in RepeatMode.allCases {
        for to in RepeatMode.allCases {
            for third in RepeatMode.allCases {
                for travelled in stride(from: 0.0, through: shape.route.length * 3, by: shape.route.length / 7.3) {
                    var journey = Journey(shape.route, mode: from)
                    journey.advance(travelled)
                    for mode in [to, third] {
                        let before = journey
                        journey.change(to: mode)
                        if gap(before, journey) > 0.001 || !agrees(journey) { smooth = false }
                        guard let biggest = biggestStep(&journey, metres: 3, count: 40) else { smooth = false; continue }
                        if biggest > 3.01 { smooth = false }
                    }
                }
            }
        }
    }
    expect(smooth, "\(shape.name): switching mode never jumps")
}

var leaving = Journey(route, mode: .loop)
leaving.advance(route.length + 20)
leaving.change(to: .once)
leaving.advance(5000)
expect(leaving.hasArrived && Geometry.distance(leaving.position, start) < 0.01, "leaving a loop on the closing leg finishes at the start")
let finished = leaving
leaving.resume()
expect(gap(finished, leaving) < 0.001 && !leaving.isReversed && leaving.progress == 0, "and setting off again starts from there")

var tiny = Journey(Route([start, Geometry.offset(start, east: 0.05, north: 0)])!, mode: .bounce)
tiny.advance(1e9)
expect(agrees(tiny) && CLLocationCoordinate2DIsValid(tiny.position), "a huge step on a tiny route stays on it")
tiny.advance(.nan)
tiny.advance(-5)
expect(agrees(tiny), "nonsense steps are ignored")

// MARK: Waits

/// Travels in small steps and returns how many seconds were spent standing still.
func standing(_ journey: inout Journey, metres: Double, ticks: Int) -> Double {
    var still = 0.0
    for _ in 0..<ticks {
        let before = journey.position
        journey.travel(metres, seconds: 0.5)
        if Geometry.distance(before, journey.position) < 0.001, !journey.hasArrived { still += 0.5 }
    }
    return still
}

var stopping = route
stopping.waits = [Wait(metres: 0, seconds: 20), Wait(metres: 100, seconds: 30), Wait(metres: route.length, seconds: 40)]
var waiter = Journey(stopping, mode: .once)
expect(near(waiter.waitingAhead, 30, 0.001) && near(waiter.nextHalt, 100, 0.2), "waits: only the middle stop is ahead")
waiter.travel(99, seconds: 1)
waiter.travel(20, seconds: 1)
expect(Geometry.distance(waiter.position, corner) < 0.2 && waiter.waitLeft == 30, "waits: stops exactly at the stop")
waiter.travel(20, seconds: 10)
expect(waiter.waitLeft == 20 && Geometry.distance(waiter.position, corner) < 0.2, "waits: stays there")
waiter.skipWait()
waiter.travel(20, seconds: 1)
expect(near(waiter.done, 120, 0.2) && waiter.waitLeft == 0, "waits: can be skipped, and don't start again")
waiter.travel(5000, seconds: 1)
expect(waiter.hasArrived && waiter.waitLeft == 0, "waits: arriving isn't a wait")

var single = Journey(stopping, mode: .once)
expect(near(standing(&single, metres: 1, ticks: 400), 30, 1), "once: waits at the middle stop")
var there = Journey(stopping, mode: .bounce)
expect(near(standing(&there, metres: 1, ticks: 200 + 60 + 80 + 200 + 60 + 40 + 5), 30 + 40 + 30 + 20, 2), "bounce: waits at both ends and in between")
var around = Journey(stopping, mode: .loop)
expect(near(standing(&around, metres: 1, ticks: Int(around.passLength) + 60 + 80 + 40 + 5), 30 + 40 + 20, 2), "loop: waits at every stop once")
var closedStops = square
closedStops.waits = [Wait(metres: 0, seconds: 10), Wait(metres: square.length, seconds: 10)]
var ring = Journey(closedStops, mode: .loop)
expect(near(standing(&ring, metres: 1, ticks: 400 + 20 + 50), 10, 1), "closed loop: start and end are one stop")
var sought = Journey(stopping, mode: .once)
sought.travel(150, seconds: 1)
sought.seek(to: 0.9)
expect(sought.waitLeft == 0, "waits: jumping along the route ends the wait")

// MARK: Resuming

for shape in shapes {
    for mode in RepeatMode.allCases {
        var journey = Journey(shape.route, mode: mode)
        journey.advance(shape.route.length * 1.3)
        let resumed = Journey(shape.route, mode: mode, done: journey.done, isReversed: journey.isReversed, waitLeft: 3)
        expect(gap(journey, resumed) < 0.001 && resumed.waitLeft == 3 && agrees(resumed), "\(shape.name), \(mode.rawValue): resumes on the same spot")
    }
}
expect(agrees(Journey(route, mode: .once, done: .nan, isReversed: false, waitLeft: -.infinity)), "resuming from damaged numbers is safe")

// MARK: Driving

let blockCorner = Geometry.offset(start, east: 0, north: 1500)
let drive = Route([start, blockCorner, Geometry.offset(blockCorner, east: 1500, north: 0)])!
for cruiseKmh in [20.0, 50, 130] {
    let cruise = cruiseKmh / 3.6
    var car = Journey(drive, mode: .once), driver = Driver()
    var fastest = 0.0, cornerSpeed = Double.infinity, biggestChange = 0.0, lights = 0, ticks = 0, wasRed = false, last = 0.0
    while !car.hasArrived && ticks < 20_000 {
        ticks += 1
        let metres = driver.metres(along: car, cruise: cruise, seconds: 0.5, random: { ($0.lowerBound + $0.upperBound) / 2 })
        if abs(car.done - 1500) < 10, metres > 0 { cornerSpeed = min(cornerSpeed, metres * 2) }
        if driver.lightLeft > 0, !wasRed { lights += 1 }
        wasRed = driver.lightLeft > 0
        fastest = max(fastest, driver.velocity)
        if !wasRed { biggestChange = max(biggestChange, driver.velocity - last) }
        last = driver.velocity
        car.travel(metres, seconds: 0.5)
    }
    let label = "driving at \(Int(cruiseKmh))"
    expect(car.hasArrived && ticks < 5000, "\(label): gets there")
    expect(fastest <= cruise + 0.001 && fastest > cruise * 0.95, "\(label): reaches the chosen speed and no more")
    expect(cornerSpeed < 6.5, "\(label): slows down for the corner")
    expect(biggestChange <= 1.001 + 1.5, "\(label): speeds up gradually")
    expect(lights >= 2, "\(label): stops at lights")
}

// MARK: GPX

func gpx(_ body: String) -> Data {
    Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" xmlns=\"http://www.topografix.com/GPX/1/1\">\(body)</gpx>".utf8)
}
func failure(_ data: Data) -> GPXError? {
    do { _ = try GPX.parse(data); return nil } catch { return error as? GPXError }
}

let track = "<trk><name>Track name</name><trkseg><trkpt lat=\"51.5\" lon=\"-0.12\"><ele>5</ele><name>Point</name></trkpt>"
    + "<trkpt lat=\"51.501\" lon=\"-0.12\"/></trkseg><trkseg><trkpt lat=\"51.502\" lon=\"-0.12\"/></trkseg></trk>"
let routePoints = "<rte><name>Route name</name><rtept lat=\"1\" lon=\"1\"/><rtept lat=\"1.01\" lon=\"1\"/></rte>"
let waypoints = "<wpt lat=\"2\" lon=\"2\"><name>Cafe</name></wpt><wpt lat=\"2.01\" lon=\"2\"/>"

let full = try! GPX.parse(gpx("<metadata><name> Fish &amp; chips </name></metadata>" + waypoints + routePoints + track))
expect(full.points.count == 3 && near(full.points[2].latitude, 51.502, 1e-9), "GPX: track points win, across segments")
expect(full.name == "Fish & chips", "GPX: name from metadata")
expect(try! GPX.parse(gpx(track)).name == "Track name", "GPX: name from the track, not from a point")
expect(try! GPX.parse(gpx("<trk><name><![CDATA[A & B]]></name><trkseg>" + track + "</trkseg></trk>")).name == "A & B", "GPX: name in CDATA")

let onlyRoute = try! GPX.parse(gpx(waypoints + routePoints))
expect(onlyRoute.points.count == 2 && onlyRoute.points[0].latitude == 1 && onlyRoute.name == "Route name", "GPX: route points next")
let onlyWaypoints = try! GPX.parse(gpx(waypoints))
expect(onlyWaypoints.points.count == 2 && onlyWaypoints.points[0].latitude == 2 && onlyWaypoints.name == nil, "GPX: waypoints last")

let messy = try! GPX.parse(gpx("<trk><trkseg><trkpt lat=\"91\" lon=\"0\"/><trkpt lat=\"0\" lon=\"181\"/><trkpt lat=\"nan\" lon=\"0\"/>"
    + "<trkpt lat=\"inf\" lon=\"0\"/><trkpt lat=\"x\" lon=\"0\"/><trkpt lon=\"0\"/><trkpt lat=\"10\" lon=\"20\"/><trkpt lat=\" 10.1 \" lon=\"20\"/></trkseg></trk>"))
expect(messy.points.count == 2 && messy.points[0].latitude == 10, "GPX: invalid coordinates are dropped")

let prefixed = Data("<g:gpx xmlns:g=\"urn:x\"><g:trk><g:trkseg><g:trkpt lat=\"1\" lon=\"1\"/><g:trkpt lat=\"2\" lon=\"1\"/></g:trkseg></g:trk></g:gpx>".utf8)
expect(try! GPX.parse(prefixed).points.count == 2, "GPX: namespace prefixes")

expect(failure(gpx("")) == .noTrack, "GPX: empty file has no track")
expect(failure(gpx("<wpt lat=\"1\" lon=\"1\"/>")) == .noTrack, "GPX: one point is not a track")
expect(failure(gpx("<wpt lat=\"1\" lon=\"1\"/><wpt lat=\"1\" lon=\"1\"/>")) == .noTrack, "GPX: one repeated point is not a track")
expect(failure(Data()) == .notGPX, "GPX: no data")
expect(failure(Data("hello".utf8)) == .notGPX, "GPX: not XML")
expect(failure(Data("<html><trkpt lat=\"1\" lon=\"1\"/><trkpt lat=\"2\" lon=\"1\"/></html>".utf8)) == .notGPX, "GPX: other XML")
expect(failure(Data(gpx(track).dropLast(20))) == .notGPX, "GPX: cut-off file")
expect(failure(Data(count: GPX.maxBytes + 1)) == .tooLarge, "GPX: too large")
expect(GPXError.tooLarge.localizedDescription.contains("10 MB"), "GPX: errors read well")

let external = "<!DOCTYPE gpx [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><gpx><metadata><name>&x;</name></metadata>" + track + "</gpx>"
expect(failure(Data(external.utf8)) == .notGPX, "GPX: external entities are refused")
let inner = "<!DOCTYPE gpx [<!ENTITY x \"boom\">]><gpx><metadata><name>&x;</name></metadata>" + track + "</gpx>"
expect(failure(Data(inner.utf8)) == .notGPX, "GPX: internal entities are refused")

print("All tests passed")
