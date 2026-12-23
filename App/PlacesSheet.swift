import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

/// Saved places and routes, and GPX import.
struct PlacesSheet: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @Environment(\.dismiss) private var dismiss
    @AppStorage("units") private var units = Units.system

    @State private var tab = Tab.places
    @State private var editMode = EditMode.inactive
    /// Where the user was when the sheet opened. Fixed, so rows don't redraw while they move.
    @State private var here: CLLocationCoordinate2D?
    @State private var renaming: Place?
    @State private var newName = ""
    @State private var isPickingFile = false
    @State private var isImporting = false

    private enum Tab: String, CaseIterable, Identifiable {
        case places = "Places", routes = "Routes"
        var id: String { rawValue }
    }

    private static let gpxTypes: [UTType] = [UTType(filenameExtension: "gpx"), UTType.xml].compactMap { $0 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabPicker
                List {
                    if tab == .places { placesContent } else { routesContent }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, $editMode)
            }
            .background(palette.page)
            .navigationTitle("Saved")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { barButtons }
        }
        .tint(palette.accent)
        .alert("Rename place", isPresented: isRenaming, presenting: renaming) { place in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { rename(place) }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: Self.gpxTypes) { result in
            switch result {
            case .success(let url): importTrack(url)
            case .failure(let error): sim.message = error.localizedDescription
            }
        }
        .messageBanner()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { here = sim.position ?? sim.reported?.coordinate }
        .onChange(of: tab) { editMode = .inactive }
        .onChange(of: isTabEmpty) { _, isEmpty in if isEmpty { editMode = .inactive } }
    }

    private var isTabEmpty: Bool { tab == .places ? sim.places.isEmpty : sim.savedRoutes.isEmpty }

    private var tabPicker: some View {
        Picker("Show", selection: $tab) {
            ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ToolbarContentBuilder
    private var barButtons: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if !isTabEmpty {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation(.snappy) { editMode = editMode.isEditing ? .inactive : .active }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Close") { dismiss() }
        }
    }

    // MARK: Places

    @ViewBuilder
    private var placesContent: some View {
        if sim.places.isEmpty {
            SearchSheet.Notice(title: "No saved places",
                               detail: "Tap the map or search to place a pin, then save it. It will be listed here.")
        } else {
            Section {
                ForEach(sim.places) { place in placeRow(place) }
                    .onDelete { sim.deletePlaces($0) }
                    .onMove { sim.movePlaces(from: $0, to: $1) }
            } footer: {
                Text(editMode.isEditing ? "Tap a place to rename it. Drag to reorder."
                     : "Touch and hold a place to share, rename or delete it.")
            }
        }
    }

    private func placeRow(_ place: Place) -> some View {
        Button { open(place) } label: {
            SearchSheet.Row(title: place.name, subtitle: distance(to: place))
        }
        .accessibilityHint(placeHint)
        .swipeActions(edge: .trailing) {
            Button("Delete", role: .destructive) { delete(place) }
            Button("Rename") { startRenaming(place) }.tint(.gray)
        }
        .contextMenu {
            if let link = Self.mapsLink(place) {
                ShareLink(item: link) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Button { startRenaming(place) } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { delete(place) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private var placeHint: String {
        if editMode.isEditing { return "Renames this place" }
        return planner.mode == .route ? "Adds it to your route" : "Shows it on the map"
    }

    private func distance(to place: Place) -> String? {
        here.map { units.distance(Geometry.distance($0, place.coordinate)) + " away" }
    }

    private func open(_ place: Place) {
        if editMode.isEditing { return startRenaming(place) }
        if planner.mode == .route && planner.trackName == nil && planner.stops.count >= Planner.maxStops {
            sim.message = "A route can have at most \(Planner.maxStops) stops. Remove one first."
            return
        }
        planner.place(place.coordinate, name: place.name, focus: true)
        Haptics.tap()
        dismiss()
    }

    private func delete(_ place: Place) {
        guard let index = sim.places.firstIndex(where: { $0.id == place.id }) else { return }
        withAnimation(.snappy) { sim.deletePlaces(IndexSet(integer: index)) }
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private func startRenaming(_ place: Place) {
        newName = place.name
        renaming = place
    }

    private func rename(_ place: Place) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { sim.renamePlace(place.id, to: trimmed) }
    }

    /// Opens in Apple Maps as a named pin.
    private static func mapsLink(_ place: Place) -> URL? {
        var link = URLComponents(string: "https://maps.apple.com/")
        link?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", place.latitude, place.longitude)),
            URLQueryItem(name: "q", value: place.name)
        ]
        return link?.url
    }

    // MARK: Routes

    @ViewBuilder
    private var routesContent: some View {
        if sim.savedRoutes.isEmpty {
            SearchSheet.Notice(title: "No saved routes",
                               detail: "Choose Route on the map, add two or more stops, then save it. You can also follow a track recorded by another app.")
        } else {
            Section {
                ForEach(sim.savedRoutes) { route in
                    Button { open(route) } label: {
                        SearchSheet.Row(title: route.name,
                                        subtitle: route.stops.count == 1 ? "1 stop" : "\(route.stops.count) stops")
                    }
                    .accessibilityHint("Shows it on the map")
                }
                .onDelete { sim.deleteRoutes($0) }
            }
        }
        importSection
    }

    private var importSection: some View {
        Section {
            Button { isPickingFile = true } label: {
                HStack {
                    Text(isImporting ? "Importing…" : "Import GPX file")
                        .foregroundStyle(isImporting ? Color.secondary : palette.accent)
                    Spacer()
                    if isImporting { ProgressView() }
                }
                .contentShape(Rectangle())
            }
            .disabled(isImporting)
        } footer: {
            Text("GPX files hold tracks recorded by running, cycling and map apps. The track opens on the map, ready to start.")
        }
    }

    private func open(_ route: SavedRoute) {
        guard !editMode.isEditing, !route.stops.isEmpty else { return }
        planner.load(route.stops.map { Stop($0.coordinate, name: $0.name, wait: $0.wait ?? 0) })
        Haptics.tap()
        dismiss()
    }

    private func importTrack(_ url: URL) {
        isImporting = true
        Task {
            // Lets the row show its progress before a large file is read.
            try? await Task.sleep(for: .milliseconds(80))
            defer { isImporting = false }
            do {
                let track = try sim.importTrack(url)
                guard Route(track.points) != nil else {
                    sim.message = "That track is too short to follow."
                    return
                }
                planner.load(track: track.points, name: track.name)
                Haptics.tap()
                dismiss()
            } catch {
                sim.message = error.localizedDescription
            }
        }
    }
}
