import CoreLocation
import Network
import SwiftUI

/// Goes through everything Drift needs, in order, and says how to fix the first thing that is wrong.
@MainActor
final class HealthCheck: ObservableObject {
    enum Item: Int, CaseIterable, Identifiable {
        case pairing, location, wifi, tunnel, access, service
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .pairing: return "Pairing file"
            case .location: return "Location access"
            case .wifi: return "Wi-Fi"
            case .tunnel: return "WireGuard tunnel"
            case .access: return "Your iPhone accepts the pairing file"
            case .service: return "Developer Mode and location service"
            }
        }
    }

    enum Result: Equatable {
        case waiting, checking, good
        case bad(fix: String, detail: String?)
    }

    @Published private(set) var results: [Item: Result] = [:]
    @Published private(set) var stage: String?
    @Published private(set) var isRunning = false

    func result(_ item: Item) -> Result { results[item] ?? .waiting }
    var isAllGood: Bool { !isRunning && Item.allCases.allSatisfy { result($0) == .good } }
    var problems: Int { results.values.filter { if case .bad = $0 { return true } else { return false } }.count }

    func run(_ sim: Simulator) async {
        guard !isRunning else { return }
        isRunning = true
        results = [:]
        defer {
            isRunning = false
            stage = nil
        }

        results[.pairing] = sim.hasPairing ? .good
            : .bad(fix: "Import the pairing file you made on your computer.", detail: nil)
        let permission = sim.locationPermission
        results[.location] = permission == .authorizedWhenInUse || permission == .authorizedAlways ? .good
            : .bad(fix: "Open the Settings app, find Drift, then allow Location while using the app.", detail: nil)
        results[.wifi] = .checking
        results[.wifi] = await Self.hasWiFi() ? .good : .bad(fix: "Turn on Wi-Fi and join a network.", detail: nil)

        // A running simulation is the best proof there is, and testing would only disturb it.
        if sim.status == .active {
            for item in [Item.tunnel, .access, .service] { results[item] = .good }
            return
        }
        guard !sim.isOn else {
            results[.tunnel] = .bad(fix: "Drift is busy connecting. Press Stop, then check again.", detail: nil)
            return
        }
        guard sim.hasPairing else { return } // The rest can't be tried without it.
        results[.tunnel] = .checking
        do {
            try await sim.testConnection { [weak self] text in
                Task { @MainActor in self?.passed(to: text) }
            }
            for item in [Item.tunnel, .access, .service] { results[item] = .good }
        } catch {
            failed(error)
        }
    }

    /// Loading the developer image means that the tunnel and pairing file already worked.
    private func passed(to text: String) {
        guard isRunning else { return }
        stage = text
        results[.tunnel] = .good
        results[.access] = .good
        results[.service] = .checking
    }

    private func failed(_ error: Error) {
        let detail = error.localizedDescription
        switch error as? LinkError {
        case .unreachable:
            results[.tunnel] = .bad(fix: "Open WireGuard and switch on Drift. If it is already on, switch it off and on again. Turn off any other VPN.", detail: nil)
        case .badAddress:
            results[.tunnel] = .bad(fix: "In Settings, under Advanced, reset the tunnel address to 10.7.0.1.", detail: nil)
        case .tunnel, .badPairing, .noPairing:
            results[.tunnel] = .good
            results[.access] = .bad(fix: "Make a new pairing file on your computer and import it. The old one stops working after some iOS updates and resets.", detail: detail)
        case .image:
            results[.tunnel] = .good
            results[.access] = .good
            results[.service] = .bad(fix: "Apple's developer files didn't load. Check your internet connection, unlock your iPhone and try again.", detail: detail)
        case .serviceMissing, .simulation, nil:
            results[.tunnel] = .good
            results[.access] = .good
            results[.service] = .bad(fix: "Turn on Developer Mode: Settings, Privacy & Security, Developer Mode. If it is already on, restart your iPhone.", detail: detail)
        }
    }

    private static func hasWiFi() async -> Bool {
        for await path in NWPathMonitor(requiredInterfaceType: .wifi) { return path.status == .satisfied }
        return false
    }

    #if DEBUG
    func demo() {
        results = [.pairing: .good, .location: .good, .wifi: .good]
        failed(LinkError.unreachable("10.7.0.1"))
    }
    #endif
}

struct CheckSheet: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CheckView()
                .navigationDestination(for: SetupStep.self) { SetupGuidePage(step: $0) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct CheckView: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @StateObject private var check = HealthCheck()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(headline).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                SetupCard {
                    ForEach(HealthCheck.Item.allCases) { item in
                        if item != .pairing { Divider() }
                        row(item)
                    }
                }
                if let stage = check.stage {
                    SetupNote("\(stage) This can take a minute the first time after a restart.")
                }
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            Button(check.isRunning ? "Checking…" : "Check again") { Task { await check.run(sim) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(check.isRunning)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
        }
        .background(palette.page.ignoresSafeArea())
        .navigationTitle("Check for problems")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            #if DEBUG
            if UserDefaults.standard.string(forKey: "demo") == "check" { return check.demo() }
            #endif
            await check.run(sim)
        }
        .onChange(of: check.isAllGood) { _, good in if good { Haptics.success() } }
    }

    private var headline: String {
        if check.isRunning { return "Checking…" }
        if check.isAllGood { return "Everything works" }
        switch check.problems {
        case 0: return "Ready to check"
        case 1: return "Found the problem"
        default: return "Found \(check.problems) problems"
        }
    }

    @ViewBuilder
    private func row(_ item: HealthCheck.Item) -> some View {
        let result = check.result(item)
        HStack(alignment: .top, spacing: 12) {
            symbol(result).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).foregroundStyle(result == .waiting ? Color.secondary : Color.primary)
                if case .bad(let fix, let detail) = result {
                    Text(fix).font(.subheadline).foregroundStyle(.secondary)
                    if let detail {
                        Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    help(for: item)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func symbol(_ result: HealthCheck.Result) -> some View {
        switch result {
        case .waiting: Image(systemName: "circle.dashed").foregroundStyle(.secondary).accessibilityLabel("Not checked")
        case .checking: ProgressView()
        case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityLabel("Works")
        case .bad: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Problem")
        }
    }

    @ViewBuilder
    private func help(for item: HealthCheck.Item) -> some View {
        switch item {
        case .pairing, .access: guide("Show me how", .pairing)
        case .tunnel: guide("Show me how", .wireGuard)
        case .service: guide("Show me how", .developerMode)
        case .location:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .helpStyle(palette)
        case .wifi: EmptyView()
        }
    }

    private func guide(_ title: String, _ step: SetupStep) -> some View {
        NavigationLink(title, value: step).helpStyle(palette)
    }
}

private extension View {
    func helpStyle(_ palette: Palette) -> some View {
        font(.subheadline.weight(.semibold)).foregroundStyle(palette.accent).frame(minHeight: 36).buttonStyle(.plain)
    }
}

/// One page of the setup guide on its own.
struct SetupGuidePage: View {
    let step: SetupStep
    @StateObject private var checker = SetupChecker()

    var body: some View {
        SetupGuideScreen(step: step, checker: checker).task { await checker.watch() }
    }
}
