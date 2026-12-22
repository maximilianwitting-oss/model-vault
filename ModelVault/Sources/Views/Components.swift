import SwiftUI

/// The app's ground: a cool workshop gray with the printed grid of a build plate fading out
/// from the top. Quiet on purpose — the models bring the color.
struct VaultBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        Canvas { context, size in
            let step: CGFloat = 26
            var minor = Path(), major = Path()
            for (index, x) in stride(from: CGFloat(0), through: size.width, by: step).enumerated() {
                let line = Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }
                if index % 5 == 0 { major.addPath(line) } else { minor.addPath(line) }
            }
            for (index, y) in stride(from: CGFloat(0), through: size.height, by: step).enumerated() {
                let line = Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
                if index % 5 == 0 { major.addPath(line) } else { minor.addPath(line) }
            }
            let ink = dark ? Color.white : Color(red: 0.10, green: 0.22, blue: 0.40)
            context.stroke(minor, with: .color(ink.opacity(dark ? 0.035 : 0.045)), lineWidth: 0.5)
            context.stroke(major, with: .color(ink.opacity(dark ? 0.075 : 0.09)), lineWidth: 0.5)
        }
        .mask(LinearGradient(colors: [.black, .black.opacity(0.15), .clear], startPoint: .top, endPoint: .bottom))
        .background(Color.vaultGround)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension Color {
    static let vaultGround = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.066, green: 0.075, blue: 0.09, alpha: 1)
            : UIColor(red: 0.935, green: 0.945, blue: 0.957, alpha: 1)
    })
    /// Cards and panels that carry content.
    static let vaultSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.13, blue: 0.152, alpha: 1)
            : UIColor(red: 0.995, green: 0.997, blue: 1, alpha: 1)
    })
}

/// Shrinks its label slightly while pressed, so cards answer the finger right away.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.35), value: configuration.isPressed)
    }
}

/// A cube that gets printed layer by layer: the empty library's picture and the viewer's
/// loading state.
struct PrintingCube: View {
    var color: Color = FilamentColor.presets[0].color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let layers = 14
    private static let period = 4.2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 40, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                draw(in: context, size: size, progress: reduceMotion ? 1 : min(t / 0.8, 1), fade: reduceMotion || t < 0.93 ? 1 : (1 - t) / 0.07)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func draw(in context: GraphicsContext, size: CGSize, progress: Double, fade: Double) {
        let half = size.width * 0.33
        let rise = half * 0.52
        let height = size.height * 0.40
        let base = CGPoint(x: size.width / 2, y: size.height * 0.72)
        let layer = height / Double(Self.layers)

        func diamond(_ scale: Double, y: Double) -> Path {
            Path { path in
                path.move(to: CGPoint(x: base.x, y: y - rise * scale))
                path.addLine(to: CGPoint(x: base.x + half * scale, y: y))
                path.addLine(to: CGPoint(x: base.x, y: y + rise * scale))
                path.addLine(to: CGPoint(x: base.x - half * scale, y: y))
                path.closeSubpath()
            }
        }
        context.fill(diamond(1.4, y: base.y), with: .color(.accentColor.opacity(0.10)))
        context.stroke(diamond(1.4, y: base.y), with: .color(.accentColor.opacity(0.35)), lineWidth: 1)

        var solid = context
        solid.opacity = fade
        let printed = progress * Double(Self.layers)
        let count = Int(printed.rounded(.up))
        for index in 0..<count {
            let bottom = base.y - Double(index) * layer
            let top = bottom - layer * 0.86
            for side in [-1.0, 1.0] {
                let face = Path { path in
                    path.move(to: CGPoint(x: base.x + side * half, y: bottom))
                    path.addLine(to: CGPoint(x: base.x, y: bottom + rise))
                    path.addLine(to: CGPoint(x: base.x, y: top + rise))
                    path.addLine(to: CGPoint(x: base.x + side * half, y: top))
                    path.closeSubpath()
                }
                solid.fill(face, with: .color(color))
                solid.fill(face, with: .color(.black.opacity(side < 0 ? 0.26 : 0.10)))
            }
            if index == count - 1 {
                solid.fill(diamond(1, y: top), with: .color(color))
                solid.fill(diamond(1, y: top), with: .color(.white.opacity(0.18)))
            }
        }

        // The nozzle runs around the edge of the current layer.
        guard progress < 1 else { return }
        let top = base.y - Double(count) * layer
        let lap = (printed - printed.rounded(.down)) * 4
        let corners = [CGPoint(x: 0, y: -rise), CGPoint(x: half, y: 0), CGPoint(x: 0, y: rise), CGPoint(x: -half, y: 0)]
        let from = corners[Int(lap) % 4], to = corners[(Int(lap) + 1) % 4], part = lap - lap.rounded(.down)
        let tip = CGPoint(x: base.x + from.x + (to.x - from.x) * part, y: top + from.y + (to.y - from.y) * part)
        let nozzle = Path { path in
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x + 6, y: tip.y - 9))
            path.addLine(to: CGPoint(x: tip.x + 6, y: tip.y - 20))
            path.addLine(to: CGPoint(x: tip.x - 6, y: tip.y - 20))
            path.addLine(to: CGPoint(x: tip.x - 6, y: tip.y - 9))
            path.closeSubpath()
        }
        context.fill(nozzle, with: .color(Color(red: 0.35, green: 0.38, blue: 0.43)))
    }
}

struct FormatBadge: View {
    let format: ModelFormat

    var body: some View {
        Text(format.displayName)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Large tappable tile used for the "add a model" actions in the library header,
/// the empty state and the add sheet.
struct ActionTile: View {
    let title: String
    let subtitle: String?
    let systemImage: String
    let tint: Color
    let action: () -> Void

    init(_ title: String, subtitle: String? = nil, systemImage: String, tint: Color, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 42, height: 42)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.vaultSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}

struct FilterChip: View {
    let title: String
    var systemImage: String?
    var iconTint: Color?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(isSelected ? Color.white : (iconTint ?? Color.primary))
                }
                Text(title)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: Capsule())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct BannerView: View {
    let banner: LibraryBanner
    var onDetails: (() -> Void)? = nil
    var onUndo: (() -> Void)? = nil
    let onDismiss: () -> Void

    private var icon: String {
        switch banner.style {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .error: "xmark.octagon.fill"
        case .progress: "arrow.down.circle"
        }
    }

    private var tint: Color {
        switch banner.style {
        case .success: .green
        case .warning: .orange
        case .error: .red
        case .progress: .accentColor
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if banner.style == .progress {
                ProgressView()
            } else {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, value: banner.id)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title)
                    .font(.subheadline.weight(.semibold))
                if let detail = banner.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            if let onDetails {
                Button("Details", action: onDetails)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
            if let onUndo {
                Button("Rückgängig", action: onUndo)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("bannerUndo")
            }
            if banner.style != .progress {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .accessibilityLabel("Schließen")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal)
        .accessibilityElement(children: .contain)
    }
}

struct PrintVolumeStatus: View {
    let volume: PrintVolume
    let modelSize: SIMD3<Float>
    let estimated: Bool
    var accessibilityID = "printVolumeStatus"

    var body: some View {
        let oversized = volume.oversizedAxes(modelSize)
        let fits = oversized.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            Label(fits ? "Passt in den Druckraum" : "Überschreitet den Druckraum",
                  systemImage: fits ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(fits ? Color.primary : Color.orange)
            Text("Druckraum: \(volume.dimensions) (B × T × H)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !oversized.isEmpty {
                Text("Zu groß: \(oversized.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if estimated {
                Text("Vergleich anhand geschätzter Modellmaße.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }
}

/// A row of filament spools to pick a color from.
struct FilamentSwatches: View {
    let selectedKey: String?
    /// Extra choices in front, e.g. the file's own colors.
    var showsOriginal = false
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if showsOriginal {
                    swatch(FilamentColor.originalKey, name: "Originalfarben", fill: AnyShapeStyle(
                        AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center)))
                }
                ForEach(FilamentColor.presets) { preset in
                    swatch(preset.id, name: preset.name, fill: AnyShapeStyle(preset.color))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
        }
        .sensoryFeedback(.selection, trigger: selectedKey)
    }

    private func swatch(_ key: String, name: String, fill: AnyShapeStyle) -> some View {
        let selected = key == selectedKey
        return Button { onSelect(key) } label: {
            ZStack {
                Circle().fill(fill)
                Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                Circle().fill(Color.vaultSurface).frame(width: 11, height: 11)
            }
            .frame(width: 38, height: 38)
            .padding(4)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0))
            .scaleEffect(selected ? 1.06 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.4), value: selected)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
