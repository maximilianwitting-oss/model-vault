import SwiftUI

/// Soft accent-tinted backdrop shared by the library and viewer so Liquid Glass elements
/// have some color to refract instead of sitting on flat white/black.
struct VaultBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            RadialGradient(
                colors: [Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.18), .clear],
                center: .topLeading, startRadius: 20, endRadius: 520
            )
            RadialGradient(
                colors: [Color.purple.opacity(colorScheme == .dark ? 0.20 : 0.10), .clear],
                center: .bottomTrailing, startRadius: 20, endRadius: 560
            )
        }
        .ignoresSafeArea()
    }
}

struct FormatBadge: View {
    let format: ModelFormat

    var body: some View {
        Text(format.displayName)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(format.tint.gradient, in: Capsule())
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
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Compact pill used for the horizontally scrolling quick actions above the grid.
struct QuickActionChip: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(title).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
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
        .accessibilityElement(children: .combine)
    }
}
