import SwiftUI
import UIKit

/// The guided first setup. It never blocks: every page can be passed, and says what is still missing.
struct OnboardingView: View {
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss
    @AppStorage("onboarded") private var onboarded = false
    @StateObject private var checker = SetupChecker()
    @State private var step: SetupStep
    @State private var importing = false

    /// Turning on Developer Mode restarts the phone, so the guide reopens on the page it was left on.
    private static let savedStep = "onboardingStep"

    init(start: SetupStep? = nil) {
        let saved = SetupStep(rawValue: UserDefaults.standard.integer(forKey: Self.savedStep))
        _step = State(initialValue: start ?? saved ?? .welcome)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            page
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .background(palette.page.ignoresSafeArea())
        .task { await checker.watch() }
        .pairingImporter(isPresented: $importing)
        .messageBanner()
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Step \(step.rawValue + 1) of \(SetupStep.allCases.count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if step != .ready {
                    Button("Skip for now") { finish() }
                        .font(.subheadline)
                        .foregroundStyle(palette.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .frame(minHeight: 44)
            HStack(spacing: 6) {
                ForEach(SetupStep.allCases) { item in
                    Capsule()
                        .fill(item.rawValue <= step.rawValue ? palette.accent : Color.primary.opacity(0.12))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    // MARK: Pages

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.title.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .id(step) // Each page starts at its top.
        .transition(.opacity)
    }

    private var title: String {
        guard step == .ready else { return step.title }
        return isComplete ? "You're ready" : "Almost ready"
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .developerMode: DeveloperModeGuide()
        case .pairing: PairingGuide()
        case .wireGuard: WireGuardGuide(checker: checker)
        case .ready: summary
        }
    }

    @ViewBuilder
    private var welcome: some View {
        Text("Drift changes the location your iPhone reports. Pick a place on the map, follow a route, or steer with a joystick.")
            .fixedSize(horizontal: false, vertical: true)
        SetupCard(title: "You need") {
            SetupInstruction(1, "This iPhone, on Wi-Fi.")
            SetupInstruction(2, "A computer and a cable, for this setup.")
            SetupInstruction(3, "The free WireGuard app. The guide shows you how to get it.")
        }
        SetupNote("You do most of this once. The guide goes one step at a time and keeps your place if you leave.")
        SetupNote("Anyone you share your location with will see the simulated one. Some apps can tell it is simulated.")
    }

    @ViewBuilder
    private var summary: some View {
        SetupCard {
            fixRow(.developerMode, opens: .developerMode)
            Divider()
            fixRow(.pairing(sim.hasPairing), opens: .pairing)
            Divider()
            fixRow(.wireGuard(checker.isConnected), opens: .wireGuard)
            Divider()
            SetupLocationRow(checker: checker)
        }
        SetupNote(isComplete
            ? "Tap Done, then tap the map to choose a place. The first start downloads about 20 MB from the internet and can take a minute."
            : "Tap a row to fix it, or tap Done and finish later in Settings.")
    }

    private func fixRow(_ row: SetupStatusRow, opens target: SetupStep) -> some View {
        Button { go(to: target) } label: {
            HStack(spacing: 8) {
                row
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }

    /// Developer Mode isn't counted, because it can't be read.
    private var isComplete: Bool { sim.hasPairing && checker.isConnected && checker.locationAllowed }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if let missing {
                Text(missing)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if needsImport {
                Button("Import file") { importing = true }
                    .buttonStyle(PrimaryButtonStyle())
            }
            HStack(spacing: Theme.gap) {
                if step != .welcome {
                    Button("Back") { move(-1) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                nextButton
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .animation(.snappy, value: missing)
    }

    @ViewBuilder
    private var nextButton: some View {
        if needsImport {
            Button { move(1) } label: { Text("Next").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryButtonStyle())
        } else if step == .ready {
            Button("Done") { finish() }.buttonStyle(PrimaryButtonStyle())
        } else {
            Button(step == .welcome ? "Start" : "Next") { move(1) }.buttonStyle(PrimaryButtonStyle())
        }
    }

    private var needsImport: Bool { step == .pairing && !sim.hasPairing }

    private var missing: String? {
        switch step {
        case .pairing where !sim.hasPairing:
            return "No pairing file yet. Drift can't change your location without it."
        case .wireGuard where !checker.isConnected:
            return "WireGuard isn't connected yet. You can go on and do this later."
        default:
            return nil
        }
    }

    // MARK: Moving

    private func move(_ offset: Int) {
        if let next = SetupStep(rawValue: step.rawValue + offset) { go(to: next) }
    }

    private func go(to next: SetupStep) {
        Haptics.tap()
        sim.message = nil
        withAnimation(.snappy) { step = next }
        UserDefaults.standard.set(next.rawValue, forKey: Self.savedStep)
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func finish() {
        UserDefaults.standard.removeObject(forKey: Self.savedStep)
        onboarded = true
        dismiss()
    }
}
