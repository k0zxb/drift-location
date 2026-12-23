import CoreLocation

enum Geometry {
    static let earthRadius = 6_371_000.0

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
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
        let a = points[low], b = points[high]
        let dLon = Geometry.wrap(b.longitude - a.longitude) // short way across the date line
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                      longitude: Geometry.wrap(a.longitude + dLon * t))
    }

    /// Position after travelling `metres` in total, going back and forth along the route.
    func bouncing(at metres: Double) -> CLLocationCoordinate2D {
        let phase = metres.truncatingRemainder(dividingBy: length * 2)
        return position(at: phase <= length ? phase : length * 2 - phase)
    }
}
