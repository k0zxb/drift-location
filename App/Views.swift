import MapKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct DriftApp: App {
    @StateObject private var simulator = Simulator()
    var body: some Scene {
        WindowGroup { HomeView().environmentObject(simulator) }
    }
}

struct HomeView: View {
    @EnvironmentObject private var sim: Simulator
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var stops: [CLLocationCoordinate2D] = []
    @State private var planning = false
    @State private var showStick = false
    @State private var showSetup = false
    @State private var showPlaces = false
    @State private var query = ""

    var body: some View {
        map
            .safeAreaInset(edge: .top) { topBar }
            .safeAreaInset(edge: .bottom) { bottomPanel }
            .sheet(isPresented: $showSetup) { SetupView() }
            .sheet(isPresented: $showPlaces) {
                PlacesView(current: stops.last ?? sim.position) { place in
                    stops = [place.coordinate]
                    look(at: place.coordinate)
                }
            }
            .alert("Drift", isPresented: hasMessage) {
                Button("OK") {}
            } message: {
                Text(sim.message ?? "")
            }
            .onOpenURL { url in if url.isFileURL { sim.importPairing(url) } }
            .task {
                Tunnel.start()
                sim.askForLocation()
                if !sim.hasPairing && !UserDefaults.standard.bool(forKey: "skipSetup") { showSetup = true }
            }
    }

    private var hasMessage: Binding<Bool> {
        // Setup shows messages itself; two presenters at once would drop one.
        Binding(get: { sim.message != nil && !showSetup }, set: { if !$0 { sim.message = nil } })
    }

    // MARK: Map

    /// Rotation is off so that "up" on the joystick is always north.
    private var map: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.pan, .zoom]) {
                UserAnnotation()
                if let route = sim.route {
                    MapPolyline(coordinates: route.points).stroke(.teal, lineWidth: 5)
                }
                ForEach(stops.indices, id: \.self) { index in
                    Marker(stops.count > 1 ? "Stop \(index + 1)" : "Pin", coordinate: stops[index]).tint(.orange)
                }
                if let position = sim.position {
                    Annotation("Simulated", coordinate: position) {
                        Image(systemName: sim.pace.icon)
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.teal, in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                    }
                }
            }
            .onTapGesture { point in
                guard let coordinate = proxy.convert(point, from: .local) else { return }
                if stops.count >= 10 { stops.removeLast() }
                if sim.route != nil { stops = [] }
                stops = planning ? stops + [coordinate] : [coordinate]
            }
        }
    }

    private func look(at coordinate: CLLocationCoordinate2D) {
        withAnimation {
            camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1200, longitudinalMeters: 1200))
        }
    }

    // MARK: Top

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search a place or paste lat, long", text: $query)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await search() } }
                Button { showPlaces = true } label: { Image(systemName: "star") }
                    .accessibilityLabel("Saved places")
                Button { showSetup = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Setup")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            StatusChip()
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }

    private func search() async {
        let numbers = query.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if numbers.count == 2, abs(numbers[0]) <= 89.9, abs(numbers[1]) <= 180 {
            return found(.init(latitude: numbers[0], longitude: numbers[1]))
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let item = try? await MKLocalSearch(request: request).start().mapItems.first {
            found(item.placemark.coordinate)
        } else {
            sim.message = "No place found for “\(query)”."
        }
    }

    private func found(_ coordinate: CLLocationCoordinate2D) {
        stops = planning ? stops + [coordinate] : [coordinate]
        look(at: coordinate)
    }

    // MARK: Bottom

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if showStick && sim.isOn {
                HStack {
                    Spacer()
                    Joystick { sim.stick = $0 }
                }
            }
            VStack(spacing: 12) {
                speedControls
                if sim.route != nil { routeProgress }
                actions
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .padding(.horizontal)
        .padding(.bottom, 4)
    }

    private var speedControls: some View {
        VStack(spacing: 6) {
            Picker("Pace", selection: $sim.pace) {
                ForEach(Pace.allCases) { Image(systemName: $0.icon).accessibilityLabel($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Slider(value: $sim.speed, in: 1...130).accessibilityLabel("Speed")
                Text("\(Int(sim.speed.rounded())) km/h").monospacedDigit().frame(width: 80, alignment: .trailing)
            }
        }
    }

    private var routeProgress: some View {
        HStack {
            Button { sim.togglePause() } label: { Image(systemName: sim.isMoving ? "pause.fill" : "play.fill") }
                .accessibilityLabel(sim.isMoving ? "Pause" : "Resume")
            Text(String(format: "%.2f of %.2f km", sim.travelled / 1000, (sim.route?.length ?? 0) / 1000))
                .monospacedDigit()
            Spacer()
            Toggle("Back and forth", isOn: $sim.repeats).fixedSize()
        }
        .font(.subheadline)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            HStack {
                Toggle(isOn: $planning) { Label("Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                Toggle(isOn: $showStick) { Label("Joystick", systemImage: "dpad") }
                if !stops.isEmpty {
                    Button("Clear") { stops = [] }
                }
                Spacer()
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .onChange(of: showStick) { _, on in
                sim.stick = .zero
                if on { sim.enableJoystick(startingAt: stops.last) }
            }
            HStack {
                primaryButton
                if sim.isOn {
                    Button(role: .destructive) { sim.stop() } label: { Text("Stop").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .disabled(sim.status == .stopping)
                }
            }
            .controlSize(.large)
        }
    }

    private var primaryButton: some View {
        Button {
            Task { await go() }
        } label: {
            Text(planning ? (stops.count < 2 ? "Tap 2 or more stops" : "Start route") : "Teleport here")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.teal)
        .disabled(planning ? stops.count < 2 : stops.isEmpty)
    }

    private func go() async {
        guard planning else {
            if let pin = stops.last { sim.teleport(to: pin) }
            return
        }
        let plan = await sim.plan(stops)
        guard let route = plan.route else {
            sim.message = "Those stops are too close together."
            return
        }
        if plan.straightLegs > 0 {
            sim.message = "Apple Maps had no directions for \(plan.straightLegs) part(s), so those go in a straight line."
        }
        sim.start(route: route)
    }
}

struct StatusChip: View {
    @EnvironmentObject private var sim: Simulator

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.footnote.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }

    private var text: String {
        switch sim.status {
        case .idle: return "Real location"
        case .working(let stage): return stage
        case .active: return sim.isConfirmed ? "Simulating, confirmed by iOS" : "Simulating, waiting for iOS…"
        case .reconnecting: return "Reconnecting…"
        case .stopping: return "Restoring real location…"
        }
    }

    private var color: Color {
        switch sim.status {
        case .idle: return .gray
        case .active: return sim.isConfirmed ? .green : .yellow
        default: return .yellow
        }
    }
}

struct Joystick: View {
    let onChange: (CGVector) -> Void
    @State private var knob = CGSize.zero
    private let radius: CGFloat = 60

    var body: some View {
        ZStack {
            Circle().fill(.regularMaterial)
            Circle().fill(.teal).frame(width: 52, height: 52).offset(knob)
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let x = drag.location.x - radius, y = drag.location.y - radius
                    let shrink = min(1, radius / max(1, hypot(x, y)))
                    knob = CGSize(width: x * shrink, height: y * shrink)
                    onChange(CGVector(dx: knob.width / radius, dy: -knob.height / radius))
                }
                .onEnded { _ in
                    withAnimation(.spring) { knob = .zero }
                    onChange(.zero)
                }
        )
        .onDisappear { onChange(.zero) }
        .accessibilityLabel("Joystick")
    }
}

struct PlacesView: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    let current: CLLocationCoordinate2D?
    let choose: (Place) -> Void

    var body: some View {
        NavigationStack {
            List {
                if let current {
                    Section("Save the current pin") {
                        HStack {
                            TextField("Name", text: $name)
                            Button("Save") { sim.save(current, name: name); name = "" }
                        }
                    }
                }
                Section("Saved") {
                    if sim.places.isEmpty { Text("Nothing saved yet").foregroundStyle(.secondary) }
                    ForEach(sim.places) { place in
                        Button(place.name) { choose(place); dismiss() }
                    }
                    .onDelete { sim.deletePlaces($0) }
                }
            }
            .navigationTitle("Places")
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SetupView: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var importing = false
    @State private var connected = false
    @State private var profile: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Developer Mode") {
                    Text("Settings › Privacy & Security › Developer Mode must be on.")
                }
                Section("2. Pairing file") {
                    Label(sim.hasPairing ? "Imported" : "Not imported",
                          systemImage: sim.hasPairing ? "checkmark.circle.fill" : "circle")
                    Button("Import file…") { importing = true }
                    if sim.hasPairing {
                        Button("Remove", role: .destructive) { sim.removePairing() }.disabled(sim.isOn)
                    }
                    Text("Create an RPPairing file with idevice_pair on a computer. It gives developer access to this iPhone, so don't share it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("3. Tunnel") {
                    Label(connected ? "WireGuard connected" : "Not connected",
                          systemImage: connected ? "checkmark.circle.fill" : "circle")
                    Button("Get WireGuard") { open("https://apps.apple.com/app/id1441195209") }
                    if let profile {
                        ShareLink("Send profile to WireGuard", item: profile)
                    }
                    LabeledContent("Address") {
                        TextField("10.7.0.1", text: $sim.host)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .disabled(sim.isOn)
                    }
                    Text("Share the profile to WireGuard once, then switch the Drift tunnel on there. It only loops back to this iPhone and carries no internet traffic. Keep the address at 10.7.0.1.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Text("The first start after a reboot loads Apple's developer image, about 20 MB, so it needs internet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Setup")
            .toolbar { Button("Done") { dismiss() } }
            .task {
                profile = try? Tunnel.exportProfile()
                while !Task.isCancelled {
                    connected = Tunnel.isConnected
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item, .data, .propertyList]) { result in
                switch result {
                case .success(let url): sim.importPairing(url)
                case .failure(let error): sim.message = error.localizedDescription
                }
            }
            .alert("Drift", isPresented: Binding(get: { sim.message != nil }, set: { if !$0 { sim.message = nil } })) {
                Button("OK") {}
            } message: {
                Text(sim.message ?? "")
            }
        }
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { openURL(url) }
    }
}
