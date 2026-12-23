import SwiftUI

@main
struct DriftApp: App {
    @StateObject private var simulator = Simulator()
    @StateObject private var planner = Planner()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(simulator)
                .environmentObject(planner)
                .tint(Theme.accent)
        }
    }
}
