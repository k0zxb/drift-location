import Network
import SwiftUI

struct SettingsSheet: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss
    @AppStorage("units") private var units = Units.system
    @AppStorage("mapStyle") private var mapStyle = "standard"
    @AppStorage("haptics") private var haptics = true
    @StateObject private var checker = SetupChecker()
    @State private var showGuide = false
    @State private var confirmRemoval = false

    private static let defaultHost = "10.7.0.1"

    var body: some View {
        NavigationStack {
            Form {
                setupSection
                pairingSection
                displaySection
                movementSection
                troubleshootingSection
                advancedSection
                aboutSection
            }
            .tint(Theme.accent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SetupStep.self) { SetupGuideScreen(step: $0, checker: checker) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await checker.watch() }
        .fullScreenCover(isPresented: $showGuide) { OnboardingView(start: .welcome) }
        .messageBanner()
    }

    // MARK: Setup

    private var setupSection: some View {
        Section("Setup") {
            NavigationLink(value: SetupStep.developerMode) { SetupStatusRow.developerMode }
            NavigationLink(value: SetupStep.pairing) { SetupStatusRow.pairing(sim.hasPairing) }
            NavigationLink(value: SetupStep.wireGuard) { SetupStatusRow.wireGuard(checker.isConnected) }
            SetupLocationRow(checker: checker)
            Button("Run setup guide again") { showGuide = true }
        }
    }

    @ViewBuilder
    private var pairingSection: some View {
        if sim.hasPairing {
            Section {
                Button("Remove pairing file", role: .destructive) { confirmRemoval = true }
                    .disabled(sim.isOn)
                    .confirmationDialog("Remove the pairing file?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { sim.removePairing() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Drift can't change your location until you import one again.")
                    }
            } footer: {
                if sim.isOn { Text("Stop the simulation first.") }
            }
        }
    }

    // MARK: Preferences

    private var displaySection: some View {
        Section("Display") {
            Picker("Units", selection: $units) {
                ForEach(Units.allCases) { Text($0.title).tag($0) }
            }
            Picker("Map style", selection: $mapStyle) {
                Text("Standard").tag("standard")
                Text("Hybrid").tag("hybrid")
                Text("Satellite").tag("imagery")
            }
            Toggle("Haptics", isOn: $haptics)
        }
    }

    private var movementSection: some View {
        Section {
            Toggle("Vary speed slightly", isOn: $sim.variesSpeed)
        } header: {
            Text("Movement")
        } footer: {
            Text("Speeds up and slows down a little, the way people really move.")
        }
    }

    // MARK: Help

    private var troubleshootingSection: some View {
        Section("Troubleshooting") {
            answer("Drift says the tunnel isn't answering",
                   "Turn on Wi-Fi. Open WireGuard and switch on Drift. Then come back and try again.")
            answer("The tunnel keeps turning off",
                   "Another VPN is probably taking over. An iPhone runs one VPN at a time, so switch the other one off, then switch on Drift in WireGuard.")
            answer("Starting is slow after a restart",
                   "After your iPhone restarts, Drift has to load Apple's developer files again. The first time, that is a download of about 20 MB. Stay connected to the internet and give it a minute.")
            answer("My location is stuck after Stop",
                   "Restart your iPhone. That always brings back your real location.")
            answer("Drift won't open any more",
                   "With a free Apple ID, the app stops working after 7 days. Install it again over the top, the same way as before. Don't delete the old one first, and your data is kept.")
            answer("Drift says the developer service isn't available",
                   "Check that Developer Mode is on: open Settings, then Privacy & Security, then Developer Mode.")
        }
    }

    private func answer(_ question: String, _ text: String) -> some View {
        DisclosureGroup {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            Text(question).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Advanced

    private var advancedSection: some View {
        Section {
            LabeledContent("Tunnel address") {
                TextField(Self.defaultHost, text: $sim.host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel("Tunnel address")
            }
            .disabled(sim.isOn)
            if sim.host != Self.defaultHost {
                Button("Reset to \(Self.defaultHost)") { sim.host = Self.defaultHost }
                    .disabled(sim.isOn)
            }
        } header: {
            Text("Advanced")
        } footer: {
            Text(addressNote)
        }
    }

    private var addressNote: String {
        if sim.isOn { return "Stop the simulation to change this." }
        if IPv4Address(sim.host) == nil { return "That isn't a valid address. Use \(Self.defaultHost)." }
        return "Leave this at \(Self.defaultHost). The profile Drift sends to WireGuard only works with that address."
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: version)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        guard let build = info?["CFBundleVersion"] as? String else { return short }
        return "\(short) (\(build))"
    }
}

/// One part of the setup guide, opened from its row in Settings.
private struct SetupGuideScreen: View {
    let step: SetupStep
    @ObservedObject var checker: SetupChecker
    @EnvironmentObject private var sim: Simulator
    @State private var importing = false

    var body: some View {
        ScrollView {
            guide
                .frame(maxWidth: 560)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if step == .pairing { importBar }
        }
        .navigationTitle(step.title)
        .navigationBarTitleDisplayMode(.inline)
        .pairingImporter(isPresented: $importing)
    }

    @ViewBuilder
    private var guide: some View {
        switch step {
        case .developerMode: DeveloperModeGuide()
        case .pairing: PairingGuide()
        case .wireGuard: WireGuardGuide(checker: checker)
        case .welcome, .ready: EmptyView()
        }
    }

    private var importBar: some View {
        VStack(spacing: 8) {
            Button(sim.hasPairing ? "Import a new file" : "Import file") { importing = true }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(sim.isOn)
            if sim.isOn {
                Text("Stop the simulation first.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}
