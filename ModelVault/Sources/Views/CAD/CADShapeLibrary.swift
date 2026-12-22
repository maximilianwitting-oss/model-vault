import SwiftUI

/// Shape categories, ordered like Tinkercad's "Basic Shapes" panel.
enum CADShapeCategory: String, CaseIterable, Identifiable {
    case basic, parts, text
    var id: String { rawValue }

    var title: String {
        switch self {
        case .basic: "Grundformen"
        case .parts: "Bauteile"
        case .text: "Text"
        }
    }

    var kinds: [CADShape.Kind] {
        switch self {
        case .basic: [.box, .roundedBox, .cylinder, .sphere, .cone, .pyramid, .hemisphere]
        case .parts: [.tube, .torus, .roof, .wedge, .polygon, .star]
        case .text: [.text]
        }
    }
}

extension CADShape.Kind {
    /// Tile accent, so the library reads at a glance instead of as a wall of gray icons.
    var tint: Color {
        switch self {
        case .box, .roundedBox: .blue
        case .cylinder, .tube: .teal
        case .sphere, .hemisphere: .indigo
        case .cone, .pyramid: .orange
        case .torus: .purple
        case .roof, .wedge: .red
        case .polygon, .star: .yellow
        case .text: .pink
        }
    }
}

/// One tappable shape in the library.
struct CADShapeTile: View {
    let kind: CADShape.Kind
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: kind.systemImage)
                    .font(compact ? .title3 : .title2)
                    .foregroundStyle(kind.tint.gradient)
                    .frame(height: compact ? 26 : 30)
                Text(kind.displayName)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
            }
            .frame(width: compact ? 64 : 76, height: compact ? 58 : 66)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .background(kind.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("shapeButton.\(kind.rawValue)")
        .accessibilityLabel("\(kind.displayName) hinzufügen")
    }
}

/// iPhone: a horizontal strip along the bottom edge, shown whenever nothing is selected —
/// the canvas keeps the full width instead of losing more than half of it to a side panel.
struct CADShapeBar: View {
    let onAdd: (CADShape.Kind) -> Void
    @State private var category: CADShapeCategory = .basic

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(CADShapeCategory.allCases) { item in
                    FilterChip(title: item.title, isSelected: category == item) { category = item }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(category.kinds, id: \.self) { kind in
                            CADShapeTile(kind: kind, compact: true) { onAdd(kind) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .scrollClipDisabled()
        }
        .padding(12)
        // Tiles scroll up to the panel's edge, but not beyond it.
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .animation(.snappy, value: category)
    }
}

/// iPad: the classic Tinkercad side panel with every category visible at once.
struct CADShapePanel: View {
    let onAdd: (CADShape.Kind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Formen")
                .font(.headline)
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(CADShapeCategory.allCases) { category in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(category.title.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                                ForEach(category.kinds, id: \.self) { kind in
                                    CADShapeTile(kind: kind) { onAdd(kind) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(width: 272)
        .frame(maxHeight: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

/// 40 pt glass icon button used by the viewport controls.
struct CADIconButton: View {
    let systemImage: String
    let label: String
    var isActive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CADIconLabel(systemImage: systemImage, isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

struct CADIconLabel: View {
    let systemImage: String
    var isActive = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .frame(width: 42, height: 42)
            .contentShape(Rectangle())
    }
}
