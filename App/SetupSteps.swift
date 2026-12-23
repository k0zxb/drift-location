import CoreLocation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The pages of the setup guide, in order. Settings opens the middle three on their own.
enum SetupStep: Int, CaseIterable, Identifiable {
    case welcome, developerMode, pairing, wireGuard, ready
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: return "Welcome to Drift"
        case .developerMode: return "Turn on Developer Mode"
        case .pairing: return "Add your pairing file"
        case .wireGuard: return "Connect WireGuard"
        case .ready: return "Ready"
        }
    }
}

/// Watches what setup still needs. Run `watch()` in a `.task`, so it only checks while the screen is up.
/// The pairing file isn't here because `sim.hasPairing` already publishes it.
@MainActor
final class SetupChecker: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var location = CLAuthorizationStatus.notDetermined
    @Published private(set) var profile: URL?
    @Published private(set) var profileError: String?

    private let locator = CLLocationManager()

    var locationAllowed: Bool { location == .authorizedWhenInUse || location == .authorizedAlways }

    func watch() async {
        Tunnel.start() // Does nothing if it is already running.
        exportProfile()
        while !Task.isCancelled {
            let connected = Tunnel.isConnected
            if connected != isConnected { isConnected = connected }
            let status = locator.authorizationStatus
            if status != location { location = status }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func exportProfile() {
        do {
            profile = try Tunnel.exportProfile()
            profileError = nil
        } catch {
            profile = nil
            profileError = error.localizedDescription
        }
    }

    /// iOS only shows its question once. After that the switch is in the Settings app.
    func fixLocation(_ sim: Simulator) {
        if location == .notDetermined {
            sim.askForLocation()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: Pieces

/// One numbered instruction. Exact button names go in **bold**.
struct SetupInstruction: View {
    @Environment(\.palette) private var palette
    let number: Int
    let text: LocalizedStringKey
    @ScaledMetric(relativeTo: .body) private var badge: CGFloat = 26

    init(_ number: Int, _ text: LocalizedStringKey) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(palette.accent)
                .frame(width: badge, height: badge)
                .background(palette.accent.opacity(0.12), in: Circle())
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A titled group of instructions.
struct SetupCard<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Smaller supporting text under the instructions.
struct SetupNote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Whether one part of setup is finished, with what to do if it isn't.
struct SetupStatusRow: View {
    enum State { case done, missing, unknown }
    let title: String
    let detail: String
    let state: State

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // Plain colours, because inside a button `.primary` means the tint.
                Text(title).foregroundStyle(Color.primary)
                Text(detail).font(.footnote).foregroundStyle(Color.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch state {
        case .done: return "checkmark.circle.fill"
        case .missing: return "exclamationmark.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    private var tint: Color {
        switch state {
        case .done: return Theme.good
        case .missing: return Theme.busy
        case .unknown: return .secondary
        }
    }
}

extension SetupStatusRow {
    static var developerMode: SetupStatusRow {
        SetupStatusRow(title: "Developer Mode", detail: "Drift can't check this. Look in the Settings app.", state: .unknown)
    }

    static func pairing(_ imported: Bool) -> SetupStatusRow {
        SetupStatusRow(title: "Pairing file", detail: imported ? "Imported" : "Not imported yet",
                       state: imported ? .done : .missing)
    }

    static func wireGuard(_ connected: Bool) -> SetupStatusRow {
        SetupStatusRow(title: "WireGuard", detail: connected ? "Connected" : "Not connected. Switch on Drift in WireGuard.",
                       state: connected ? .done : .missing)
    }

    @MainActor
    static func location(_ checker: SetupChecker) -> SetupStatusRow {
        let detail: String
        if checker.locationAllowed {
            detail = "Allowed"
        } else if checker.location == .notDetermined {
            detail = "Tap here, then tap Allow While Using App."
        } else {
            detail = "Off. Tap here, then Location, then While Using the App."
        }
        return SetupStatusRow(title: "Location access", detail: detail, state: checker.locationAllowed ? .done : .missing)
    }
}

/// Location access, with a tap to fix it while it is off.
struct SetupLocationRow: View {
    @ObservedObject var checker: SetupChecker
    @EnvironmentObject private var sim: Simulator

    var body: some View {
        if checker.locationAllowed {
            SetupStatusRow.location(checker)
        } else {
            Button { checker.fixLocation(sim) } label: { SetupStatusRow.location(checker) }
                .buttonStyle(.plain)
        }
    }
}

extension View {
    /// The file picker for the pairing file. Any file can be picked, because its type depends on how it was sent.
    func pairingImporter(isPresented: Binding<Bool>) -> some View {
        modifier(PairingImporter(isPresented: isPresented))
    }
}

private struct PairingImporter: ViewModifier {
    @EnvironmentObject private var sim: Simulator
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.item, .data, .propertyList]) { result in
                switch result {
                case .success(let url): sim.importPairing(url)
                case .failure(let error): sim.message = error.localizedDescription
                }
            }
            .onChange(of: sim.hasPairing) { _, imported in
                if imported { Haptics.success() }
            }
    }
}

// MARK: Guides

struct DeveloperModeGuide: View {
    var body: some View {
        VStack(spacing: 16) {
            SetupCard {
                SetupInstruction(1, "Open the **Settings** app.")
                SetupInstruction(2, "Tap **Privacy & Security**.")
                SetupInstruction(3, "Scroll to the bottom and tap **Developer Mode**.")
                SetupInstruction(4, "Switch it on, then tap **Restart**.")
                SetupInstruction(5, "After the restart, unlock your iPhone. Say yes to the Developer Mode question and enter your passcode.")
                SetupInstruction(6, "Open Drift again.")
            }
            SetupNote("Already on? Good, go to the next step. It often is, because most ways of installing Drift need it.")
            SetupNote("iOS doesn't let apps check this switch, so Drift can't show a tick here.")
        }
    }
}

struct PairingGuide: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @State private var showSteps = false
    private let download = URL(string: "https://github.com/jkcoxson/idevice_pair/releases")

    var body: some View {
        VStack(spacing: 16) {
            if sim.hasPairing {
                SetupCard {
                    SetupStatusRow.pairing(true)
                    SetupNote("This part is done. You only need a new file if Drift says the old one stopped working.")
                    Button(showSteps ? "Hide the steps" : "Show the steps") {
                        withAnimation(.snappy) { showSteps.toggle() }
                    }
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                }
            } else {
                SetupNote("This file lets Drift talk to your iPhone. You make it once, on a computer.")
            }
            if showSteps || !sim.hasPairing { steps }
            SetupCard(title: "Keep it private") {
                SetupNote("Anyone with this file could get into your iPhone's developer tools. Don't share it. Once it's imported, delete the email.")
            }
        }
    }

    @ViewBuilder
    private var steps: some View {
        SetupCard(title: "On your computer") {
            SetupInstruction(1, "Download **idevice_pair** from github.com/jkcoxson/idevice_pair/releases")
            if let download {
                ShareLink(item: download) { Text("Send me the link").frame(maxWidth: .infinity) }
                    .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
            }
            SetupNote("On Windows, install iTunes first. Your iPhone also needs a passcode.")
            SetupInstruction(2, "Plug in your iPhone and unlock it. If it asks, tap **Trust**.")
            SetupInstruction(3, "Open idevice_pair and pick your iPhone from the list.")
            SetupInstruction(4, "Choose **Remote pairing**. Don't choose Lockdown.")
            SetupInstruction(5, "Click **Create**. Keep your iPhone unlocked on the Home Screen.")
            SetupInstruction(6, "Click **Save to file…**")
        }
        SetupCard(title: "Send it to this iPhone") {
            SetupInstruction(1, "On the computer, email the file to yourself.")
            SetupInstruction(2, "On this iPhone, open that email and tap the attachment.")
            SetupInstruction(3, "Tap the **Share** button \(Image(systemName: "square.and.arrow.up")), then **Save to Files**.")
            SetupInstruction(4, "Tap **On My iPhone**, then **Save**.")
        }
        SetupCard(title: "Import it") {
            SetupInstruction(1, "Tap **Import file** at the bottom of this screen.")
            SetupInstruction(2, "Tap the file you saved.")
            SetupNote("Can't see it? Tap **Browse**, then **On My iPhone**.")
        }
    }
}

struct WireGuardGuide: View {
    @Environment(\.palette) private var palette
    @ObservedObject var checker: SetupChecker
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            SetupCard { SetupStatusRow.wireGuard(checker.isConnected) }
            SetupCard(title: "First time only") {
                SetupInstruction(1, "Install the free WireGuard app.")
                Button {
                    if let url = URL(string: "https://apps.apple.com/app/id1441195209") { openURL(url) }
                } label: {
                    Text("Get WireGuard").frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
                SetupInstruction(2, "Tap the button below, then tap **WireGuard** in the row of apps.")
                sendButton
                SetupNote("No WireGuard in the row? Swipe it to the end and tap **More**.")
                SetupInstruction(3, "If iOS asks to add a VPN, tap **Allow** and enter your passcode.")
            }
            SetupCard(title: "Each time you use Drift") {
                SetupInstruction(1, "Turn on Wi-Fi.")
                SetupInstruction(2, "Open WireGuard and switch on **Drift**.")
                SetupInstruction(3, "Come back here. It should say Connected within a few seconds.")
            }
            SetupNote("An iPhone runs one VPN at a time, so switching on Drift turns any other VPN off. Your internet traffic doesn't go through Drift.")
        }
    }

    @ViewBuilder
    private var sendButton: some View {
        if let profile = checker.profile {
            ShareLink(item: profile) { Text("Send profile to WireGuard").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
        } else if let error = checker.profileError {
            Text("Couldn't make the profile. \(error)")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Button { checker.exportProfile() } label: { Text("Try again").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 50)
        }
    }
}
