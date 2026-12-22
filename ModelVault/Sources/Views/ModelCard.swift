import SwiftUI

struct ModelThumbnail: View {
    let model: ModelFile
    var cornerRadius: CGFloat = 20
    var padding: CGFloat = 12
    @Environment(LibraryStore.self) private var store
    @State private var thumbnail: UIImage?
    @State private var failed = false
    /// The rendered model's own average color; files can bring colors the paint doesn't know about.
    @State private var renderedColor: Color?

    var body: some View {
        let paint = store.paint(for: model)
        ZStack {
            Color.vaultSurface
            // A soft pool of the filament color, like light bouncing off the print.
            RadialGradient(colors: [glow(paint).opacity(0.22), glow(paint).opacity(0.03)],
                           center: UnitPoint(x: 0.5, y: 0.62), startRadius: 4, endRadius: 170)
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .padding(padding)
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                    .id(ObjectIdentifier(thumbnail))
            } else {
                Image(systemName: failed ? "exclamationmark.triangle" : "cube.transparent")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tertiary)
                    .symbolEffect(.pulse, isActive: !failed)
                    .accessibilityLabel(failed ? "Vorschau nicht verfügbar" : "Vorschau wird geladen")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: "\(model.id)|\(model.modifiedDate.timeIntervalSince1970)|\(paint.cacheKey)|\(store.thumbnailGeneration)") {
            let image = await store.thumbnail(for: model)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.4, bounce: 0.25)) {
                thumbnail = image
                renderedColor = image?.averageVisibleColor
                failed = image == nil
            }
        }
    }

    private func glow(_ paint: ModelPaint) -> Color {
        renderedColor ?? paint.uiColor.map { Color(uiColor: $0) } ?? .accentColor
    }
}

private extension UIImage {
    /// Average of the non-transparent pixels, computed by drawing into a single pixel.
    var averageVisibleColor: Color? {
        guard let cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn, pixel[3] > 8 else { return nil }
        let alpha = Double(pixel[3])
        return Color(.sRGB, red: Double(pixel[0]) / alpha, green: Double(pixel[1]) / alpha, blue: Double(pixel[2]) / alpha)
    }
}

struct ModelCard: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelThumbnail(model: model)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    ModelStatusIcons(model: model)
                        .padding(10)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(model.format.displayName) · \(model.formattedSize)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ModelRow: View {
    let model: ModelFile

    var body: some View {
        HStack(spacing: 14) {
            ModelThumbnail(model: model, cornerRadius: 14, padding: 4)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    FormatBadge(format: model.format)
                    Text("\(model.formattedSize) · \(model.modifiedDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            ModelStatusIcons(model: model)
        }
        .padding(10)
        .background(Color.vaultSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct ModelStatusIcons: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store

    var body: some View {
        HStack(spacing: 6) {
            if store.isPinned(model) {
                icon("pin.fill", .accentColor, "Angeheftet")
            }
            if store.isFavorite(model) {
                icon("star.fill", Color(red: 0.93, green: 0.64, blue: 0.05), "Favorit")
            }
            if store.isQueued(model) {
                icon("printer.fill", .secondary, "Auf der Druckliste")
            } else if store.hasBeenPrinted(model) {
                icon("checkmark.circle.fill", .green, "Gedruckt")
            }
        }
        .font(.caption.weight(.semibold))
    }

    private func icon(_ name: String, _ style: Color, _ label: String) -> some View {
        Image(systemName: name)
            .foregroundStyle(style)
            .accessibilityLabel(label)
            .transition(.symbolEffect(.drawOn))
    }
}

/// A model that opens on tap and offers its actions on long press — used by every grid, list
/// and shelf. `namespace` lets the viewer grow out of the tapped card.
struct ModelLink<Content: View>: View {
    let model: ModelFile
    let sourceID: String
    let namespace: Namespace.ID
    let onOpen: () -> Void
    var onSelect: (() -> Void)?
    @ViewBuilder let content: Content
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Button(action: onOpen) { content }
            .buttonStyle(PressableStyle())
            .matchedTransitionSource(id: sourceID, in: namespace)
            .contextMenu {
                if let onSelect {
                    Button("Auswählen", systemImage: "checkmark.circle", action: onSelect)
                }
                ModelActionMenuItems(model: model)
            } preview: {
                ModelThumbnail(model: model, cornerRadius: 0, padding: 20)
                    .frame(width: 280, height: 280)
                    .environment(store)
            }
    }
}

extension View {
    /// Cards rise slightly into place as they scroll in from the bottom edge.
    func cardScrollEffect(enabled: Bool) -> some View {
        scrollTransition(.animated(.spring(duration: 0.4, bounce: 0.15)), axis: .vertical) { content, phase in
            content
                .scaleEffect(enabled && phase == .bottomTrailing ? 0.94 : 1)
                .opacity(enabled && phase == .bottomTrailing ? 0.4 : 1)
        }
    }
}
