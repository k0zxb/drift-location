import SwiftUI
import UIKit

/// The one place for colours, shapes and shared controls. Screens use these instead of their own values.
enum Theme {
    /// Drift's teal: anything simulated, selected or tappable.
    static let accent = dynamic(light: (0.00, 0.47, 0.49), dark: (0.27, 0.85, 0.80))
    /// Text and icons on top of `accent`.
    static let onAccent = dynamic(light: (1, 1, 1), dark: (0.02, 0.15, 0.16))
    /// Pins and stops the user has placed but not started.
    static let pin = dynamic(light: (0.87, 0.36, 0.10), dark: (1.00, 0.58, 0.32))
    static let good = Color.green
    static let busy = Color.orange

    static let gap: CGFloat = 12
    static let cardRadius: CGFloat = 26
    static let controlRadius: CGFloat = 14

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

extension View {
    /// The floating surface used over the map: Liquid Glass on iOS 26, a blurred material before that.
    @ViewBuilder
    func surface<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        }
    }

    func card() -> some View {
        surface(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// Shows `sim.message` at the top until dismissed. Put it on the root of every screen and sheet.
    func messageBanner() -> some View { modifier(MessageBanner()) }
}

/// Full-width main action.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(isEnabled ? Theme.onAccent : Color.secondary)
            .background(isEnabled ? Theme.accent : Color.primary.opacity(0.08), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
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

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isActive ? Theme.accent : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .surface(Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct MessageBanner: ViewModifier {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message = sim.message {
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
                .foregroundStyle(.primary)
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                .padding(.horizontal)
                .padding(.top, 8)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: sim.message)
    }
}

enum Haptics {
    static var isOn: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }
    static func tap() { if isOn { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
    static func success() { if isOn { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
}
