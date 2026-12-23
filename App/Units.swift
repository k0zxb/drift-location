import Foundation

/// How distances and speeds are shown. Everything is stored in metres and km/h.
/// In views: `@AppStorage("units") private var units = Units.system`
enum Units: String, CaseIterable, Identifiable {
    case metric, imperial
    var id: String { rawValue }

    static var system: Units { Locale.current.measurementSystem == .metric ? .metric : .imperial }

    private static let kmPerMile = 1.609344

    var title: String { self == .metric ? "Kilometres" : "Miles" }
    var speedSymbol: String { self == .metric ? "km/h" : "mph" }

    /// Converts km/h to the number to display.
    func speedValue(_ kmh: Double) -> Double { self == .metric ? kmh : kmh / Self.kmPerMile }

    /// "5 km/h" or "3.1 mph"
    func speed(_ kmh: Double) -> String {
        let value = speedValue(kmh)
        let isWhole = abs(value - value.rounded()) < 0.05 || value >= 20
        return String(format: isWhole ? "%.0f %@" : "%.1f %@", value, speedSymbol)
    }

    /// "350 m", "2.4 km", "600 ft" or "1.5 mi"
    func distance(_ metres: Double) -> String {
        if self == .metric {
            return metres < 1000 ? String(format: "%.0f m", metres)
                : String(format: metres < 100_000 ? "%.1f km" : "%.0f km", metres / 1000)
        }
        let miles = metres / 1000 / Self.kmPerMile
        return miles < 0.2 ? String(format: "%.0f ft", metres * 3.28084)
            : String(format: miles < 100 ? "%.1f mi" : "%.0f mi", miles)
    }

    /// "45 sec", "12 min" or "1 hr 5 min"
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds < 8_640_000 else { return "–" }
        if seconds < 60 { return "\(max(0, Int(seconds.rounded()))) sec" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }
}
