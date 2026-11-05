import SwiftUI

struct ModelThumbnail: View {
    let model: ModelFile
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 14
    @Environment(LibraryStore.self) private var store
    @State private var thumbnail: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [model.format.tint.opacity(0.22), model.format.tint.opacity(0.04)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .padding(padding)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if failed {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(model.format.tint.opacity(0.7))
            } else {
                ProgressView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: "\(model.id)|\(model.modifiedDate.timeIntervalSince1970)|\(store.thumbnailGeneration)") {
            let image = await store.thumbnail(for: model)
            withAnimation(.smooth(duration: 0.25)) {
                thumbnail = image
                failed = image == nil
            }
        }
    }
}

struct ModelCard: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelThumbnail(model: model)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    FormatBadge(format: model.format).padding(10)
                }
                .overlay(alignment: .topTrailing) {
                    if store.isFavorite(model) {
                        Image(systemName: "star.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.yellow)
                            .padding(7)
                            .glassEffect(.regular, in: Circle())
                            .padding(8)
                            .transition(.scale.combined(with: .opacity))
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(model.formattedSize) · \(model.modifiedDate.formatted(.relative(presentation: .named)))")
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
    @Environment(LibraryStore.self) private var store

    var body: some View {
        HStack(spacing: 14) {
            ModelThumbnail(model: model, cornerRadius: 14, padding: 6)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if store.isFavorite(model) {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }
                HStack(spacing: 6) {
                    FormatBadge(format: model.format)
                    Text("\(model.formattedSize) · \(model.modifiedDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
