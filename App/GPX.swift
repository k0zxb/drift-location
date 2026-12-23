import CoreLocation
import Foundation

enum GPXError: LocalizedError {
    case tooLarge, unreadable, notGPX, noTrack

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "That file is too large. GPX files can be up to \(GPX.maxBytes / 1_000_000) MB."
        case .unreadable: return "That file couldn't be opened. Copy it to this iPhone in the Files app, then try again."
        case .notGPX: return "That isn't a GPX file, or it is damaged."
        case .noTrack: return "That GPX file has no track to follow. It needs at least two different points."
        }
    }
}

/// Reads the path out of a GPX file: its track points, or its route points, or its waypoints.
enum GPX {
    static let maxBytes = 10_000_000

    static func parse(_ data: Data) throws -> (name: String?, points: [CLLocationCoordinate2D]) {
        guard data.count <= maxBytes else { throw GPXError.tooLarge }
        // GPX never defines its own XML entities. A file that does is broken or hostile.
        guard data.range(of: Data("<!ENTITY".utf8)) == nil else { throw GPXError.notGPX }
        let reader = GPXReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.isGPX else { throw GPXError.notGPX }

        let candidates = [reader.track, reader.route, reader.waypoints]
        guard let points = candidates.first(where: { Route($0) != nil }) else { throw GPXError.noTrack }
        return (reader.fileName ?? reader.trackName ?? reader.routeName, points)
    }
}

private final class GPXReader: NSObject, XMLParserDelegate {
    var isGPX = false
    var track: [CLLocationCoordinate2D] = []
    var route: [CLLocationCoordinate2D] = []
    var waypoints: [CLLocationCoordinate2D] = []
    var fileName: String?
    var trackName: String?
    var routeName: String?

    private var stack: [String] = [] // elements we are inside, outermost first
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        let element = Self.local(elementName)
        if stack.isEmpty { isGPX = element == "gpx" }
        stack.append(element)
        text = ""

        switch element {
        case "trkpt": if let point = Self.point(attributes) { track.append(point) }
        case "rtept": if let point = Self.point(attributes) { route.append(point) }
        case "wpt": if let point = Self.point(attributes) { waypoints.append(point) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let element = stack.popLast()
        guard element == "name", let parent = stack.last else { return }
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty else { return }
        switch parent {
        case "metadata", "gpx": fileName = fileName ?? name
        case "trk": trackName = trackName ?? name
        case "rte": routeName = routeName ?? name
        default: break // the name of a single point
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if stack.last == "name" { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if stack.last == "name", let string = String(data: CDATABlock, encoding: .utf8) { text += string }
    }

    /// "gpx:trkpt" and "trkpt" mean the same thing here.
    private static func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    private static func point(_ attributes: [String: String]) -> CLLocationCoordinate2D? {
        guard let latitude = number(attributes["lat"]), let longitude = number(attributes["lon"]) else { return nil }
        let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return CLLocationCoordinate2DIsValid(point) ? point : nil
    }

    private static func number(_ text: String?) -> Double? {
        guard let value = text.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), value.isFinite else { return nil }
        return value
    }
}
