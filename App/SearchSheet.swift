import MapKit
import SwiftUI

/// Finds a place by name, address, coordinates or map link, and puts it on the map.
struct SearchSheet: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @Environment(\.dismiss) private var dismiss
    @AppStorage("units") private var units = Units.system

    @StateObject private var completer = Completer()
    @State private var query = ""
    @State private var lookup = Lookup.idle
    @State private var resolving: MKLocalSearchCompletion?
    @State private var work: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    /// The full search that runs when the user presses search.
    private enum Lookup {
        case idle, searching, found([MKMapItem]), failed(Problem)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if let routeHint {
                Text(routeHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            List {
                if text.isEmpty { history } else { answers(for: text) }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(palette.page)
        .messageBanner()
        .presentationDragIndicator(.visible)
        .onAppear { isFocused = true }
        .onDisappear { work?.cancel() }
        .onChange(of: query) { queryChanged() }
    }

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var here: CLLocationCoordinate2D? { sim.position ?? sim.reported?.coordinate }

    // MARK: Header

    private var searchBar: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Place, address or coordinates", text: $query)
                    .focused($isFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit(submit)
                    .frame(minHeight: 44)
                if !query.isEmpty {
                    Button {
                        query = ""
                        isFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear text")
                }
            }
            .padding(.leading, 12)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))

            Button("Cancel") { dismiss() }
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .fixedSize()
        }
        .tint(palette.accent)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private var isRouteFull: Bool {
        planner.mode == .route && planner.trackName == nil && planner.stops.count >= Planner.maxStops
    }

    private var routeHint: String? {
        guard planner.mode == .route else { return nil }
        if planner.trackName != nil { return "Choosing a place replaces the imported track with a new route." }
        if isRouteFull { return "This route has \(Planner.maxStops) stops, the most it can hold. Remove one to add another." }
        return "The place you choose is added to your route as stop \(planner.stops.count + 1)."
    }

    // MARK: Nothing typed

    @ViewBuilder
    private var history: some View {
        if sim.recents.isEmpty && sim.places.isEmpty {
            Notice(title: "Search for anywhere",
                   detail: "Type a place or address, or paste coordinates or a link from Apple Maps or Google Maps. Places you choose are listed here next time.")
        }
        if !sim.recents.isEmpty {
            Section {
                ForEach(sim.recents) { place in
                    Button { choose(place.coordinate, name: place.name) } label: {
                        Row(title: place.name, subtitle: away(place.coordinate))
                    }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Button { withAnimation(.snappy) { sim.clearRecents() } } label: {
                        Text("Clear")
                            .foregroundStyle(palette.accent)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear recent places")
                }
                .font(.subheadline)
                .textCase(nil)
            }
        }
        if !sim.places.isEmpty { savedSection(sim.places) }
    }

    private func savedSection(_ places: [Place]) -> some View {
        Section {
            ForEach(places) { place in
                Button { choose(place.coordinate, name: place.name, remember: false) } label: {
                    Row(title: place.name, subtitle: away(place.coordinate))
                }
            }
        } header: {
            Text("Saved").font(.subheadline).textCase(nil)
        }
    }

    // MARK: Something typed

    @ViewBuilder
    private func answers(for text: String) -> some View {
        let reading = CoordinateText.read(text)
        if let reading, CoordinateText.isValid(reading) {
            Section {
                Button { choose(reading, name: nil) } label: {
                    Row(title: CoordinateText.label(reading),
                        subtitle: ["Coordinates", away(reading)].compactMap { $0 }.joined(separator: " · "))
                }
            }
        } else if reading != nil {
            Notice(title: "Those coordinates are out of range",
                   detail: "Latitude comes first and goes from -89.9 to 89.9. Longitude goes from -180 to 180.")
        } else if CoordinateText.isLink(text) {
            Notice(title: "No location in that link",
                   detail: "Short map links don't include the position. Open the link in a browser and copy the full address, or search for the place by name.")
        }
        if !CoordinateText.isLink(text) { matches(for: text) }
    }

    @ViewBuilder
    private func matches(for text: String) -> some View {
        switch lookup {
        case .idle:
            suggestions(for: text)
        case .searching:
            Busy()
        case .found(let items):
            Section {
                ForEach(items, id: \.self) { item in
                    Button { choose(item.placemark.coordinate, name: item.name) } label: {
                        Row(title: item.name ?? "Unnamed place", subtitle: details(of: item))
                    }
                }
            } header: {
                Text(items.count == 1 ? "1 result" : "\(items.count) results").font(.subheadline).textCase(nil)
            }
        case .failed(let problem):
            Notice(title: problem.title, detail: problem.detail,
                   actionTitle: problem.canRetry ? "Try again" : nil, action: search)
        }
    }

    @ViewBuilder
    private func suggestions(for text: String) -> some View {
        let saved = Array(sim.places.lazy.filter { $0.name.localizedStandardContains(text) }.prefix(3))
        if !saved.isEmpty { savedSection(saved) }

        if !completer.suggestions.isEmpty {
            Section {
                ForEach(completer.suggestions, id: \.self) { suggestion in
                    Button { resolve(suggestion) } label: {
                        Row(title: suggestion.title,
                            subtitle: suggestion.subtitle,
                            isBusy: resolving == suggestion)
                    }
                    .disabled(resolving != nil)
                }
            }
        } else if let problem = completer.problem {
            Notice(title: problem.title, detail: problem.detail, actionTitle: "Try again") {
                completer.update(text, near: here, force: true)
            }
        } else if completer.isLoading {
            Busy()
        }

        if completer.problem == nil {
            Section {
                Button(action: submitSearch) {
                    Text("Search for “\(text)”")
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Text helpers

    private func away(_ coordinate: CLLocationCoordinate2D) -> String? {
        here.map { units.distance(Geometry.distance($0, coordinate)) + " away" }
    }

    private func details(of item: MKMapItem) -> String {
        let distance = here.map { units.distance(Geometry.distance($0, item.placemark.coordinate)) }
        return [distance, item.placemark.title].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Actions

    private func queryChanged() {
        work?.cancel()
        resolving = nil
        lookup = .idle
        completer.update(CoordinateText.isLink(text) ? "" : text, near: here)
    }

    private func submit() {
        if let coordinate = CoordinateText.parse(text) {
            choose(coordinate, name: nil)
        } else if !text.isEmpty && !CoordinateText.isLink(text) {
            search()
        }
    }

    private func submitSearch() {
        isFocused = false
        search()
    }

    private func search() {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let here { request.region = Completer.region(around: here) }
        work?.cancel()
        resolving = nil
        lookup = .searching
        work = Task {
            do {
                let items = try await MKLocalSearch(request: request).start().mapItems
                if Task.isCancelled { return }
                lookup = items.isEmpty ? .failed(.nothingFound) : .found(items)
            } catch {
                if Task.isCancelled { return }
                lookup = .failed(Problem(error))
            }
        }
    }

    private func resolve(_ suggestion: MKLocalSearchCompletion) {
        guard hasRoom() else { return }
        work?.cancel()
        resolving = suggestion
        work = Task {
            var problem = Problem.nothingFound
            do {
                let request = MKLocalSearch.Request(completion: suggestion)
                let item = try await MKLocalSearch(request: request).start().mapItems.first
                if Task.isCancelled { return }
                if let item {
                    choose(item.placemark.coordinate, name: suggestion.title)
                    return
                }
            } catch {
                if Task.isCancelled { return }
                problem = Problem(error)
            }
            resolving = nil
            sim.message = "\(problem.title). \(problem.detail)"
        }
    }

    private func choose(_ coordinate: CLLocationCoordinate2D, name: String?, remember: Bool = true) {
        guard hasRoom() else { return }
        planner.place(coordinate, name: name, focus: true)
        if remember { sim.addRecent(coordinate, name: name ?? CoordinateText.label(coordinate)) }
        Haptics.tap()
        dismiss()
    }

    private func hasRoom() -> Bool {
        if isRouteFull { sim.message = "A route can have at most \(Planner.maxStops) stops. Remove one first." }
        return !isRouteFull
    }
}

// MARK: - Rows, shared with PlacesSheet

extension SearchSheet {
    /// A name with one line of detail. Takes plain values, so unchanged rows aren't redrawn.
    struct Row: View {
        let title: String
        var subtitle: String?
        var isBusy = false

        var body: some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Color.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isBusy { ProgressView() }
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    /// Empty and error states. They sit inside the list so they scroll at large text sizes.
    struct Notice: View {
        @Environment(\.palette) private var palette
        let title: String
        let detail: String
        var actionTitle: String?
        var action: () -> Void = {}

        var body: some View {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                if let actionTitle {
                    Button(action: action) {
                        Text(actionTitle)
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

private struct Busy: View {
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Searching…").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Errors in plain words

private struct Problem {
    let title: String
    let detail: String
    var canRetry = true

    static let nothingFound = Problem(title: "No places found",
                                      detail: "Check the spelling, or add a town or country.",
                                      canRetry: false)
}

private extension Problem {
    init(_ error: Error) {
        switch (error as? MKError)?.code {
        case .placemarkNotFound?:
            self = .nothingFound
        case .loadingThrottled?:
            self.init(title: "Too many searches", detail: "Apple Maps asked for a pause. Wait a moment, then try again.")
        default:
            self.init(title: "Can't reach Apple Maps",
                      detail: "Check your internet connection. Pasted coordinates and saved places work offline.")
        }
    }

    var isNothingFound: Bool { !canRetry }
}

// MARK: - Live suggestions

@MainActor
private final class Completer: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var suggestions: [MKLocalSearchCompletion] = []
    @Published private(set) var problem: Problem?
    @Published private(set) var isLoading = false

    private let engine = MKLocalSearchCompleter()
    private var hasRegion = false

    override init() {
        super.init()
        engine.delegate = self
        engine.resultTypes = [.address, .pointOfInterest]
    }

    static func region(around center: CLLocationCoordinate2D) -> MKCoordinateRegion {
        MKCoordinateRegion(center: center, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
    }

    func update(_ text: String, near center: CLLocationCoordinate2D?, force: Bool = false) {
        if let center, !hasRegion {
            engine.region = Self.region(around: center)
            hasRegion = true
        }
        guard !text.isEmpty else {
            engine.cancel()
            engine.queryFragment = ""
            suggestions = []
            problem = nil
            isLoading = false
            return
        }
        if force { engine.queryFragment = "" }
        guard engine.queryFragment != text else { return }
        problem = nil
        isLoading = true
        engine.queryFragment = text
    }

    // MapKit calls these on the main thread.

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { finish(problem: nil) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(problem: Problem(error)) }
    }

    private func finish(problem newProblem: Problem?) {
        guard !engine.queryFragment.isEmpty else { return } // The field was cleared meanwhile.
        isLoading = false
        if let newProblem {
            suggestions = []
            // Finding nothing is not a failure here: the row for a full search is still offered.
            problem = newProblem.isNothingFound ? nil : newProblem
        } else {
            suggestions = engine.results
            problem = nil
        }
    }
}

// MARK: - Coordinates in text

/// Reads coordinates people paste: "51.5007, -0.1246", "51.5007° N, 0.1246° W", 51°30'2.5"N 0°7'28.6"W,
/// and Apple Maps, Google Maps and geo: links.
enum CoordinateText {
    /// The coordinates in `text`, if there are any and Drift can go there.
    static func parse(_ text: String) -> CLLocationCoordinate2D? {
        guard let found = read(text), isValid(found) else { return nil }
        return found
    }

    /// The coordinates in `text` even when they are out of range.
    static func read(_ text: String) -> CLLocationCoordinate2D? {
        var clean = text
        for (from, to) in [("−", "-"), ("º", "°"), ("’", "'"), ("′", "'"), ("”", "\""), ("″", "\""), ("''", "\"")] {
            clean = clean.replacingOccurrences(of: from, with: to)
        }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "()[]").union(.whitespacesAndNewlines))
        return isLink(clean) ? readLink(clean) : readTyped(clean)
    }

    static func isValid(_ c: CLLocationCoordinate2D) -> Bool {
        abs(c.latitude) <= 89.9 && abs(c.longitude) <= 180
    }

    static func isLink(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.hasPrefix("geo:") || ["://", "maps.", "/maps"].contains { lower.contains($0) }
    }

    static func label(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }

    private static func readLink(_ text: String) -> CLLocationCoordinate2D? {
        guard let raw = text.components(separatedBy: .whitespacesAndNewlines).first(where: isLink) else { return nil }
        let link = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: "+", with: " ")
        let number = #"(-?\d{1,3}(?:\.\d+)?)"#
        let pair = #"\#(number)\s*,\s*\#(number)"#

        // The place itself first; "@" is only where the map was centred.
        var patterns = ["!3d\(number)!4d\(number)"]
        for key in ["coordinate", "ll", "q", "query", "destination", "daddr", "center"] {
            patterns.append(#"[?&]\#(key)=(?:loc:)?\s*\#(pair)\s*(?=$|[&#(])"#)
        }
        patterns.append(#"/(?:search|place)/\#(pair)\s*(?=$|[/?#])"#)
        patterns.append("@\(pair)(?=$|[,/?&#])")
        patterns.append("^geo:\(pair)(?=$|[,;?])")

        for pattern in patterns {
            if let found = groups(pattern, in: link),
               let latitude = Double(found[0] ?? ""), let longitude = Double(found[1] ?? "") {
                return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            }
        }
        return nil
    }

    private static func readTyped(_ text: String) -> CLLocationCoordinate2D? {
        // Two bare whole numbers are more likely part of an address.
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: ".,;°'NSEWnsew")) != nil else { return nil }

        let angle = #"([-+]?\d{1,3}(?:\.\d+)?)\s*°?(?:\s*(\d{1,2}(?:\.\d+)?)\s*')?(?:\s*(\d{1,2}(?:\.\d+)?)\s*")?"#
        let gap = #"[\s,;]+"#
        let lettersAfter = #"^\#(angle)\s*([NSEW])?\#(gap)\#(angle)\s*([NSEW])?$"#
        let lettersBefore = #"^([NSEW])\s*\#(angle)\#(gap)([NSEW])\s*\#(angle)$"#

        let first: (value: Double, letter: String), second: (value: Double, letter: String)
        if let g = groups(lettersAfter, in: text),
           let a = degrees(g[0], g[1], g[2], g[3]), let b = degrees(g[4], g[5], g[6], g[7]) {
            first = a
            second = b
        } else if let g = groups(lettersBefore, in: text),
                  let a = degrees(g[1], g[2], g[3], g[0]), let b = degrees(g[5], g[6], g[7], g[4]) {
            first = a
            second = b
        } else {
            return nil
        }

        let firstIsLongitude = "EW".contains(first.letter) && !first.letter.isEmpty
        let secondIsLatitude = "NS".contains(second.letter) && !second.letter.isEmpty
        if firstIsLongitude || secondIsLatitude {
            // Longitude came first. Two letters for the same direction make no sense.
            guard first.letter.isEmpty || firstIsLongitude, second.letter.isEmpty || secondIsLatitude else { return nil }
            return CLLocationCoordinate2D(latitude: second.value, longitude: first.value)
        }
        return CLLocationCoordinate2D(latitude: first.value, longitude: second.value)
    }

    private static func degrees(_ whole: String?, _ minutes: String?, _ seconds: String?,
                                _ letter: String?) -> (value: Double, letter: String)? {
        guard let whole, let value = Double(whole) else { return nil }
        let minutes = minutes.flatMap { Double($0) } ?? 0, seconds = seconds.flatMap { Double($0) } ?? 0
        guard minutes < 60, seconds < 60 else { return nil }
        let size = abs(value) + minutes / 60 + seconds / 3600
        let letter = letter?.uppercased() ?? ""
        let isNegative = whole.hasPrefix("-") || letter == "S" || letter == "W"
        return (isNegative ? -size : size, letter)
    }

    /// The capture groups of the first match; nil for groups that took no part.
    private static func groups(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
