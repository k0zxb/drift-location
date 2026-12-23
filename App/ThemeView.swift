import SwiftUI
import UIKit

/// Picks a theme, adjusts the glass and colours, and changes the app icon. Everything applies at once.
struct ThemeView: View {
    @EnvironmentObject private var themes: ThemeStore
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 150

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 16) {
                    ForEach(ThemeSpec.presets) { spec in themeButton(spec) }
                }
                glassSection
                colorSection
                iconSection
            }
            .padding(20)
        }
        .background(palette.page.ignoresSafeArea())
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func themeButton(_ spec: ThemeSpec) -> some View {
        let isSelected = themes.spec.id == spec.id
        return Button {
            Haptics.tap()
            withAnimation(.snappy) { themes.spec = spec }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                // The selected card shows the user's own adjustments.
                ThemePreview(spec: isSelected ? themes.spec : spec)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(isSelected ? palette.accent : Color.primary.opacity(0.1), lineWidth: isSelected ? 3 : 1)
                    }
                HStack(spacing: 6) {
                    Text(spec.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                    if isSelected { Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(palette.accent) }
                }
                .padding(.leading, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spec.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Adjusting

    private var glassSection: some View {
        ThemeGroup(title: "Glass") {
            Picker("Glass", selection: $themes.spec.glass) {
                ForEach(GlassLevel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if themes.spec.tint != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Color strength")
                    Slider(value: $themes.spec.strength, in: 0...1) { Text("Color strength") }
                }
            }
            Picker("Appearance", selection: $themes.appearance) {
                ForEach(ThemeStore.Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if themes.spec.glass == .clear {
                Text("Clear glass shows the most map. If text is hard to read, raise the color strength or use Frosted.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var colorSection: some View {
        ThemeGroup(title: "Your own colors") {
            ColorPicker("Buttons and route", selection: color(\.accent), supportsOpacity: false).frame(minHeight: 36)
            ColorPicker("Pins", selection: color(\.pin), supportsOpacity: false).frame(minHeight: 36)
            ColorPicker("Panels", selection: tint, supportsOpacity: false).frame(minHeight: 36)
            if themes.spec != original {
                Button("Put \(original.name) back to normal") {
                    withAnimation(.snappy) { themes.spec = original }
                }
                .foregroundStyle(palette.accent)
                .frame(minHeight: 36)
            }
            Text("Drift darkens or lightens a color when that is needed to keep text readable.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var original: ThemeSpec { ThemeSpec.presets.first { $0.id == themes.spec.id } ?? .drift }

    private func color(_ key: WritableKeyPath<ThemeSpec, RGB>) -> Binding<Color> {
        Binding(get: { themes.spec[keyPath: key].color }, set: { themes.spec[keyPath: key] = RGB($0) })
    }

    private var tint: Binding<Color> {
        Binding(get: { (themes.spec.tint ?? .white).color }, set: { themes.spec.tint = RGB($0) })
    }

    // MARK: Icon

    private var iconSection: some View {
        ThemeGroup(title: "App icon") { IconPicker() }
    }
}

private extension RGB {
    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        // Wide-gamut colours can fall outside 0...1.
        self.init(min(1, max(0, Double(r))), min(1, max(0, Double(g))), min(1, max(0, Double(b))))
    }
}

private struct ThemeGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

/// A small map with the real panel style on top, so what you see is what you get.
private struct ThemePreview: View {
    let spec: ThemeSpec
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(spec)
        ZStack(alignment: .bottom) {
            map(palette)
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    Capsule().fill(palette.accent).frame(height: 14)
                    Capsule().fill(Color.primary.opacity(0.12)).frame(height: 14)
                    Capsule().fill(Color.primary.opacity(0.12)).frame(height: 14)
                }
                Capsule().fill(palette.accent).frame(height: 22)
                    .overlay(Capsule().fill(palette.onAccent).frame(width: 44, height: 4))
            }
            .padding(9)
            .surface(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(8)
        }
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.palette, palette)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func map(_ palette: Palette) -> some View {
        let isDark = scheme == .dark
        let land = isDark ? Color(white: 0.17) : Color(red: 0.95, green: 0.94, blue: 0.91)
        let road = isDark ? Color(white: 0.30) : Color.white
        let park = isDark ? Color(red: 0.13, green: 0.27, blue: 0.19) : Color(red: 0.74, green: 0.88, blue: 0.68)
        let water = isDark ? Color(red: 0.12, green: 0.22, blue: 0.36) : Color(red: 0.62, green: 0.82, blue: 0.95)
        return Canvas { context, size in
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(land))
            context.fill(Path(ellipseIn: CGRect(x: -w * 0.2, y: h * 0.3, width: w * 0.65, height: h * 0.55)), with: .color(park))
            var river = Path()
            river.move(to: CGPoint(x: w * 0.78, y: -10))
            river.addCurve(to: CGPoint(x: w * 0.72, y: h + 10), control1: CGPoint(x: w * 1.05, y: h * 0.35),
                           control2: CGPoint(x: w * 0.55, y: h * 0.6))
            context.stroke(river, with: .color(water), lineWidth: 24)
            for line in [(0.0, 0.22, 1.0, 0.30), (0.0, 0.68, 1.0, 0.56), (0.30, 0.0, 0.42, 1.0), (0.58, 0.0, 0.52, 1.0)] {
                var path = Path()
                path.move(to: CGPoint(x: w * line.0, y: h * line.1))
                path.addLine(to: CGPoint(x: w * line.2, y: h * line.3))
                context.stroke(path, with: .color(road), lineWidth: 5)
            }
            var route = Path()
            route.move(to: CGPoint(x: w * 0.14, y: h * 0.23))
            route.addLine(to: CGPoint(x: w * 0.33, y: h * 0.25))
            route.addLine(to: CGPoint(x: w * 0.56, y: h * 0.27))
            route.addLine(to: CGPoint(x: w * 0.575, y: h * 0.12))
            context.stroke(route, with: .color(palette.accent), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            let pin = CGRect(x: w * 0.575 - 6, y: h * 0.12 - 6, width: 12, height: 12)
            context.fill(Path(ellipseIn: pin.insetBy(dx: -2, dy: -2)), with: .color(.white))
            context.fill(Path(ellipseIn: pin), with: .color(palette.pin))
        }
    }
}

private struct IconPicker: View {
    @EnvironmentObject private var sim: Simulator
    @Environment(\.palette) private var palette
    @State private var current = UIApplication.shared.alternateIconName

    /// Nil is the standard icon.
    private let icons: [(name: String?, title: String)] = [
        (nil, "Drift"), ("IconBeige", "Beige"), ("IconRose", "Rose"), ("IconLavender", "Lavender"), ("IconOcean", "Ocean"),
        ("IconForest", "Forest"), ("IconSunset", "Sunset"), ("IconMidnight", "Midnight"), ("IconMono", "Mono"),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 12)], spacing: 14) {
            ForEach(icons, id: \.title) { icon in
                Button { choose(icon.name) } label: {
                    VStack(spacing: 6) {
                        Image((icon.name ?? "AppIcon") + "Preview")
                            .resizable()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .padding(3)
                            .overlay {
                                RoundedRectangle(cornerRadius: 17, style: .continuous)
                                    .strokeBorder(current == icon.name ? palette.accent : .clear, lineWidth: 2.5)
                            }
                        Text(icon.title).font(.caption).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(icon.title) icon")
                .accessibilityAddTraits(current == icon.name ? .isSelected : [])
            }
        }
    }

    private func choose(_ name: String?) {
        guard name != current else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                current = name
            } catch {
                sim.message = "iOS didn't change the icon. \(error.localizedDescription)"
            }
        }
    }
}
