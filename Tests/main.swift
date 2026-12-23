// Run with: swiftc App/Geometry.swift Tests/main.swift -o /tmp/geometry-tests && /tmp/geometry-tests
import CoreLocation
import Foundation

func expect(_ condition: Bool, _ name: String) {
    print(condition ? "pass  \(name)" : "FAIL  \(name)")
    if !condition { exit(1) }
}
func at(_ latitude: Double, _ longitude: Double) -> CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

expect(near(Geometry.distance(at(0, 0), at(0, 1)), 111_195, 5), "one degree at the equator")

let start = at(51.5, -0.12)
let moved = Geometry.offset(start, east: 30, north: 40)
expect(near(Geometry.distance(start, moved), 50, 0.05), "offset covers the right distance")
expect(moved.latitude > start.latitude && moved.longitude > start.longitude, "offset goes north-east")
expect(near(Geometry.offset(at(0, 179.9999), east: 100, north: 0).longitude, -179.9992, 0.0002), "offset wraps at the date line")

expect(Route([start]) == nil, "one point is not a route")
expect(Route([start, start]) == nil, "duplicate points are not a route")

let corner = Geometry.offset(start, east: 0, north: 100)
let end = Geometry.offset(corner, east: 100, north: 0)
let route = Route([start, corner, corner, end])!
expect(near(route.length, 200, 0.2), "route length")
expect(Geometry.distance(route.position(at: 100), corner) < 0.2, "halfway is the corner")
expect(Geometry.distance(route.position(at: 9999), end) < 0.01, "stops at the end")
expect(Geometry.distance(route.position(at: -5), start) < 0.01, "clamps at the start")
expect(Geometry.distance(route.bouncing(at: route.length * 2 - 1), start) < 1.1, "back and forth returns")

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
print("All geometry tests passed")
