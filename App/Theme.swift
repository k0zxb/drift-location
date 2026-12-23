import SwiftUI
import UIKit

/// How see-through the floating panels are.
enum GlassLevel: String, Codable, CaseIterable, Identifiable {
    case clear, frosted, solid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .clear: return "Clear"
        case .frosted: return "Frosted"
        case .solid: return "Solid"
        }
    }
}

/// Everything that makes up a look. The light and dark versions are worked out from these few colours.
struct ThemeSpec: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var accent: RGB
    /// Pins and stops that aren't running yet.
    var pin: RGB
    /// Colours the panels and screens. Nil leaves them neutral.
    var tint: RGB?
    /// 0...1
    var strength = 0.5
    var glass = GlassLevel.frosted

    private static let orange = RGB(0.87, 0.36, 0.10)

    static let presets: [ThemeSpec] = [
        .init(id: "drift", name: "Drift", accent: RGB(0.00, 0.50, 0.52), pin: orange, tint: nil),
        .init(id: "beige", name: "Beige glass", accent: RGB(0.55, 0.36, 0.20), pin: RGB(0.75, 0.30, 0.16),
              tint: RGB(0.93, 0.84, 0.69), strength: 0.5, glass: .clear),
        .init(id: "rose", name: "Rose", accent: RGB(0.78, 0.22, 0.40), pin: RGB(0.50, 0.25, 0.62),
              tint: RGB(0.98, 0.80, 0.84)),
        .init(id: "lavender", name: "Lavender", accent: RGB(0.44, 0.32, 0.80), pin: RGB(0.82, 0.30, 0.46),
              tint: RGB(0.85, 0.80, 0.98)),
        .init(id: "ocean", name: "Ocean", accent: RGB(0.05, 0.40, 0.82), pin: RGB(0.90, 0.38, 0.16),
              tint: RGB(0.70, 0.87, 0.99)),
        .init(id: "forest", name: "Forest", accent: RGB(0.16, 0.45, 0.25), pin: RGB(0.76, 0.42, 0.08),
              tint: RGB(0.80, 0.90, 0.76)),
        .init(id: "sunset", name: "Sunset", accent: RGB(0.85, 0.30, 0.14), pin: RGB(0.62, 0.18, 0.50),
              tint: RGB(1.00, 0.82, 0.64)),
        .init(id: "midnight", name: "Midnight", accent: RGB(0.34, 0.36, 0.90), pin: RGB(0.90, 0.36, 0.55),
              tint: RGB(0.55, 0.58, 0.95), strength: 0.7),
        .init(id: "ice", name: "Clear ice", accent: RGB(0.10, 0.44, 0.60), pin: orange,
              tint: RGB(0.92, 0.97, 1.00), strength: 0.3, glass: .clear),
        .init(id: "mono", name: "Mono", accent: RGB(0.12, 0.12, 0.13), pin: RGB(0.42, 0.42, 0.45), tint: nil, glass: .solid),
    ]
    static let drift = presets[0]
}

/// A theme's ready-to-use colours. Views read it from the environment, so they redraw when the theme changes.
struct Palette: Equatable {
    let spec: ThemeSpec
    let accent: Color
    /// Text and icons on top of `accent`.
    let onAccent: Color
    let pin: Color
    /// Laid into the glass of floating panels.
    let glassTint: Color?
    /// The panels when they aren't see-through.
    let solidPanel: Color
    /// Behind lists and full screens.
    let page: Color
    /// For the Lock Screen, which has its own background.
    let accentLight: RGB

    static func == (a: Palette, b: Palette) -> Bool { a.spec == b.spec }

    init(_ spec: ThemeSpec) {
        self.spec = spec
        // Any chosen colour is adjusted until it can be read: at least 4.5 to 1 for text on the accent.
        accentLight = spec.accent.darkened(to: 0.18)
        accent = Self.dynamic(accentLight, spec.accent.lightened(to: 0.42))
        onAccent = Self.dynamic(.white, spec.accent.lightened(to: 0.42).mixed(with: .black, 0.86))
        pin = Self.dynamic(spec.pin.darkened(to: 0.20), spec.pin.lightened(to: 0.40))

        let grayLight = RGB(0.95, 0.95, 0.97), grayDark = RGB(0.07, 0.07, 0.08)
        guard let tint = spec.tint else {
            glassTint = nil
            solidPanel = Color(uiColor: .secondarySystemGroupedBackground)
            page = Color(uiColor: .systemGroupedBackground)
            return
        }
        // Light panels stay light enough for black text, dark ones dark enough for white text.
        let light = tint.lightened(to: 0.55), dark = tint.mixed(with: .black, 0.72).darkened(to: 0.05)
        glassTint = Self.dynamic(light, dark, alpha: 0.15 + 0.7 * spec.strength)
        solidPanel = Self.dynamic(RGB.white.mixed(with: light, 0.3 + 0.7 * spec.strength),
                                  grayDark.mixed(with: dark, 0.4 + 0.6 * spec.strength))
        page = Self.dynamic(grayLight.mixed(with: light, 0.2 + 0.5 * spec.strength),
                            grayDark.mixed(with: dark, 0.2 + 0.5 * spec.strength))
    }

    private static func dynamic(_ light: RGB, _ dark: RGB, alpha: Double = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: alpha)
        })
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(.drift)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// The chosen theme, remembered between launches.
@MainActor
final class ThemeStore: ObservableObject {
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var style: UIUserInterfaceStyle {
            switch self {
            case .system: return .unspecified
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    @Published var spec: ThemeSpec {
        didSet {
            palette = Palette(spec)
            if let data = try? JSONEncoder().encode(spec) { UserDefaults.standard.set(data, forKey: "theme") }
        }
    }
    @Published private(set) var palette: Palette
    @Published var appearance: Appearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applyAppearance()
        }
    }

    init() {
        var saved = UserDefaults.standard.data(forKey: "theme").flatMap { try? JSONDecoder().decode(ThemeSpec.self, from: $0) }
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "demoTheme") { saved = ThemeSpec.presets.first { $0.id == name } }
        #endif
        let spec = saved ?? .drift
        self.spec = spec
        palette = Palette(spec)
        appearance = UserDefaults.standard.string(forKey: "appearance").flatMap(Appearance.init(rawValue:)) ?? .system
    }

    /// Set on the window, so open sheets change too.
    func applyAppearance() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = appearance.style }
        }
    }
}

/// Shapes and fixed colours that are the same in every theme.
enum Theme {
    static let good = Color.green
    static let busy = Color.orange

    static let gap: CGFloat = 12
    static let cardRadius: CGFloat = 26
    static let controlRadius: CGFloat = 14
}

// MARK: - Surfaces

/// The floating surface used over the map: Liquid Glass on iOS 26, a blurred material before that.
private struct Surface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if palette.spec.glass == .solid || reduceTransparency {
            content
                .background(palette.solidPanel, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        } else if #available(iOS 26.0, *) {
            content.glassEffect((palette.spec.glass == .clear ? Glass.clear : Glass.regular).tint(palette.glassTint), in: shape)
        } else {
            content
                .background(palette.glassTint ?? .clear, in: shape)
                .background(palette.spec.glass == .clear ? .ultraThinMaterial : .regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        }
    }
}

extension View {
    func surface<S: Shape>(_ shape: S) -> some View { modifier(Surface(shape: shape)) }

    func card() -> some View {
        surface(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// Shows `sim.message` at the top until dismissed. Put it on the root of every screen and sheet.
    func messageBanner() -> some View { modifier(MessageBanner()) }
}

// MARK: - Buttons

/// Full-width main action.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration) }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.palette) private var palette

        var body: some View {
            configuration.label
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(isEnabled ? palette.onAccent : Color.secondary)
                .background(isEnabled ? palette.accent : Color.primary.opacity(0.08), in: Capsule())
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Capsule())
        }
    }
}

/// Quieter action beside a primary one. Pass a tint for destructive actions.
struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .primary
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .foregroundStyle(isEnabled ? tint : Color.secondary)
            .background(tint.opacity(0.10), in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}

/// Round 44-point icon button for use over the map.
struct RoundIconButton: View {
    let icon: String
    let label: String
    var isActive = false
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isActive ? palette.accent : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .surface(Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Messages

private struct MessageBanner: ViewModifier {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @State private var showsCheck = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message = sim.message {
                    banner(message)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: sim.message)
            .background { Color.clear.sheet(isPresented: $showsCheck) { CheckSheet() } }
    }

    private func banner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { UIPasteboard.general.string = message } label: {
                    Image(systemName: "doc.on.doc").frame(width: 32, height: 32)
                }
                .accessibilityLabel("Copy message")
                Button { sim.message = nil } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }
                .accessibilityLabel("Dismiss")
            }
            if sim.offersCheck {
                Button {
                    sim.message = nil
                    showsCheck = true
                } label: {
                    Text("Find the problem").frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle(tint: palette.accent))
            }
        }
        .foregroundStyle(Color.primary)
        .padding(14)
        .background(palette.solidPanel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        .padding(.horizontal)
        .padding(.top, 8)
    }
}

enum Haptics {
    static var isOn: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }
    static func tap() { if isOn { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
    static func success() { if isOn { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
}
