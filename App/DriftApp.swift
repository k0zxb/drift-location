import SwiftUI

@main
struct DriftApp: App {
    @StateObject private var simulator = Simulator()
    @StateObject private var planner = Planner()
    @StateObject private var themes = ThemeStore()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(simulator)
                .environmentObject(planner)
                .environmentObject(themes)
                .environment(\.palette, themes.palette)
                .tint(themes.palette.accent)
        }
    }
}
