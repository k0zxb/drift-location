import SwiftUI

/// The root screen: the map, with the few controls that float over it.
struct HomeView: View {
    @EnvironmentObject private var sim: Simulator
    @EnvironmentObject private var planner: Planner
    @EnvironmentObject private var themes: ThemeStore
    @AppStorage("mapStyle") private var mapStyle = "standard"
    @AppStorage("onboarded") private var onboarded = false
    @State private var sheet: Sheet?
    @State private var showOnboarding = false
    /// The map keeps the simulated position in view. Panning turns it off, the location button turns it on.
    @State private var isFollowing = true

    private enum Sheet: Identifiable {
        case search, places, settings, save(SaveSheet.Kind), check, theme
        var id: String {
            switch self {
            case .search: return "search"
            case .places: return "places"
            case .settings: return "settings"
            case .save: return "save"
            case .check: return "check"
            case .theme: return "theme"
            }
        }
    }

    var body: some View {
        screen
            .messageBanner()
            .sheet(item: $sheet) { content(of: $0) }
            .fullScreenCover(isPresented: $showOnboarding) { OnboardingView() }
            .onOpenURL { open($0) }
            .onChange(of: sim.pace, initial: true) { _, pace in planner.use(pace.transport) }
            .onChange(of: planner.mode) { _, mode in
                if mode != .joystick { sim.stick = .zero }
            }
            .onChange(of: themes.palette, initial: true) { _, palette in sim.accent = palette.accentLight }
            .task { startUp() }
    }

    private var screen: some View {
        MapCanvas(isFollowing: $isFollowing)
            // Keeps the simulated position clear of the joystick.
            .safeAreaPadding(.bottom, showsJoystick ? 100 : 0)
            .overlay(alignment: .bottomTrailing) { sideControls }
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomPanel }
            .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func content(of sheet: Sheet) -> some View {
        switch sheet {
        case .search: SearchSheet()
        case .places: PlacesSheet()
        case .settings: SettingsSheet()
        case .save(let kind): SaveSheet(kind: kind)
        case .check: CheckSheet()
        case .theme: NavigationStack { ThemeView() }
        }
    }

    // MARK: Startup and files

    private func startUp() {
        Tunnel.start()
        themes.applyAppearance()
        Task { await Alerts.scheduleExpiry() }
        sim.askForLocation()
        if !sim.hasPairing && !onboarded && !UserDefaults.standard.bool(forKey: "skipSetup") {
            showOnboarding = true
        }
        #if DEBUG
        if let demo = UserDefaults.standard.string(forKey: "demo") { show(demo: demo) }
        #endif
    }

    #if DEBUG
    /// Opens a known screen for the build's screenshots.
    private func show(demo name: String) {
        Demo.apply(name, sim: sim, planner: planner)
        switch name {
        case "search": sheet = .search
        case "places": sheet = .places
        case "savePlace": if let pin = planner.pin { sheet = .save(.place(pin)) }
        case "settings", "expiry": sheet = .settings
        case "check": sheet = .check
        case "theme": sheet = .theme
        case "onboarding": showOnboarding = true
        default: break
        }
    }
    #endif

    private func open(_ url: URL) {
        guard url.isFileURL else { return }
        guard url.pathExtension.lowercased() == "gpx" else { return sim.importPairing(url) }
        do {
            let track = try sim.importTrack(url)
            sheet = nil
            planner.load(track: track.points, name: track.name)
        } catch {
            sim.message = error.localizedDescription
        }
    }

    // MARK: Top

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                searchButton
                RoundIconButton(icon: "bookmark", label: "Saved places and routes") { sheet = .places }
                RoundIconButton(icon: "gearshape", label: "Settings") { sheet = .settings }
            }
            StatusPill()
            if Expiry.isSoon, let text = Expiry.text { expiryPill(text) }
            #if DEBUG
            if UserDefaults.standard.string(forKey: "demo") == "card", let card = sim.demoCard {
                LockScreenCard(state: card).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
            #endif
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, Theme.gap)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func expiryPill(_ text: String) -> some View {
        Button { sheet = .settings } label: {
            Label("\(text). Renew it", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .surface(Capsule())
    }

    private var searchButton: some View {
        Button { sheet = .search } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Search places").lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .surface(Capsule())
        .accessibilityLabel("Search places")
    }

    // MARK: Bottom

    private var bottomPanel: some View {
        ControlPanel(
            onSaveRoute: { sheet = .save(.route(planner.stops)) },
            onSavePlace: { stop in sheet = .save(.place(stop)) }
        )
        .frame(maxWidth: 560)
        .padding(.horizontal, Theme.gap)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Sits over the visible part of the map, so it always clears the panel whatever its height.
    private var sideControls: some View {
        HStack(alignment: .bottom, spacing: Theme.gap) {
            if showsJoystick {
                JoystickPad().transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
            }
            VStack(spacing: 10) {
                styleMenu
                if canShowRoute {
                    RoundIconButton(icon: "arrow.up.left.and.arrow.down.right", label: "Show whole route", action: showRoute)
                        .transition(.opacity)
                }
                RoundIconButton(icon: tracksPosition ? "location.fill" : "location",
                                label: sim.position == nil ? "Go to your location" : "Go to the simulated location",
                                isActive: tracksPosition, action: showLocation)
            }
        }
        .padding(.trailing, Theme.gap)
        .padding(.bottom, Theme.gap)
        .animation(.snappy, value: showsJoystick)
        .animation(.snappy, value: canShowRoute)
    }

    private var showsJoystick: Bool { planner.mode == .joystick && sim.isOn }
    private var tracksPosition: Bool { sim.position != nil && isFollowing }
    private var canShowRoute: Bool { sim.route != nil || planner.stops.count >= 2 }

    private func showRoute() {
        planner.fit(sim.route?.points ?? planner.preview?.points ?? planner.stops.map(\.coordinate))
    }

    private func showLocation() {
        if let position = sim.position {
            isFollowing = true
            planner.look(at: position)
        } else if let real = sim.reported {
            planner.look(at: real.coordinate)
        } else {
            sim.askForLocation()
            sim.message = "Your location isn't known yet. Check that Drift may use your location in Settings, then try again."
        }
    }

    private var styleMenu: some View {
        Menu {
            Picker("Map style", selection: $mapStyle) {
                Label("Standard", systemImage: "map").tag("standard")
                Label("Hybrid", systemImage: "square.2.layers.3d").tag("hybrid")
                Label("Satellite", systemImage: "globe").tag("imagery")
            }
        } label: {
            Image(systemName: "square.2.layers.3d")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .surface(Circle())
        .accessibilityLabel("Map style")
    }
}
