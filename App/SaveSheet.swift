import CoreLocation
import SwiftUI

/// Names a place or route before saving it.
struct SaveSheet: View {
    @Environment(\.palette) private var palette
    enum Kind: Identifiable {
        case place(Stop), route([Stop])

        var id: String {
            switch self {
            case .place(let stop): return "place-\(stop.id)"
            case .route(let stops): return "route-" + stops.map(\.id.uuidString).joined(separator: "-")
            }
        }
    }

    let kind: Kind

    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var hasTyped = false
    @State private var isLookingUp = false
    @FocusState private var isFocused: Bool
    /// Grows with the text size so nothing is cut off.
    @ScaledMetric private var height: CGFloat = 270

    init(kind: Kind) { self.kind = kind }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                titleRow
                nameField
                Text(detail)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Save", action: save)
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .messageBanner()
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .onAppear { isFocused = true }
        .task { await suggestName() }
    }

    private var titleRow: some View {
        HStack {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { dismiss() } label: {
                Text("Cancel")
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var nameField: some View {
        HStack(spacing: 8) {
            TextField("Name", text: typedName, prompt: Text(isLookingUp ? "Looking up a name…" : fallbackName))
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit(save)
                .frame(minHeight: 50)
            if isLookingUp && name.isEmpty { ProgressView() }
        }
        .padding(.horizontal, 14)
        .background(Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }

    /// Notes when the user types, so a late suggestion never replaces their text.
    private var typedName: Binding<String> {
        Binding(get: { name }, set: { new in
            if new != name { hasTyped = true }
            name = new
        })
    }

    private var title: String {
        switch kind {
        case .place: return "Save place"
        case .route: return "Save route"
        }
    }

    private var detail: String {
        switch kind {
        case .place(let stop): return CoordinateText.label(stop.coordinate)
        case .route(let stops): return stops.count == 1 ? "1 stop" : "\(stops.count) stops"
        }
    }

    /// Used when the name is left empty.
    private var fallbackName: String {
        switch kind {
        case .place: return detail
        case .route: return "Route with \(detail)"
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? fallbackName : trimmed
        switch kind {
        case .place(let stop): sim.save(stop.coordinate, name: label)
        case .route(let stops): sim.saveRoute(stops, name: label)
        }
        Haptics.success()
        dismiss()
    }

    // MARK: Suggested name

    private func suggestName() async {
        isLookingUp = true
        let suggestion: String?
        switch kind {
        case .place(let stop):
            suggestion = await Self.name(of: stop)
        case .route(let stops):
            suggestion = await Self.name(of: stops)
        }
        isLookingUp = false
        if let suggestion, !hasTyped, !Task.isCancelled { name = suggestion }
    }

    private static func name(of stops: [Stop]) async -> String? {
        guard let first = stops.first, let last = stops.last,
              let start = await name(of: first), let end = await name(of: last) else { return nil }
        return start == end ? "Loop from \(start)" : "\(start) to \(end)"
    }

    private static func name(of stop: Stop) async -> String? {
        if let name = stop.name, !name.isEmpty { return name }
        let location = CLLocation(latitude: stop.latitude, longitude: stop.longitude)
        guard let found = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
        return found.areasOfInterest?.first ?? found.name ?? found.locality ?? found.country
    }
}
