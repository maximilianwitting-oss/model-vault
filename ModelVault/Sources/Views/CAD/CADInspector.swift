import SwiftUI

/// The selected shape's properties (Fusion's/Blender's properties panel, Tinkercad's shape
/// inspector), split into tabs so it stays one compact card on an iPhone.
struct CADInspector: View {
    enum Tab: String, CaseIterable, Identifiable {
        case size, rotate, shape
        var id: String { rawValue }
        var title: String {
            switch self {
            case .size: "Maße"
            case .rotate: "Drehen"
            case .shape: "Form"
            }
        }
    }

    let document: CADDocument
    let shape: CADShape
    var fieldFocus: FocusState<Bool>.Binding
    let onRename: () -> Void
    let onPattern: () -> Void

    @State private var tab: Tab = .size
    @State private var uniformScale = false
    @State private var textDraft = ""
    @State private var showingColors = false

    private enum Field {
        case width, depth, height, rotationX, rotationY, rotationZ, positionX, positionY, positionZ
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Picker("Rolle", selection: Binding(
                get: { shape.role },
                set: { _ in document.toggleSelectedRole() }
            )) {
                Text("Feste Form").tag(CADShape.Role.solid)
                Text("Aussparung (Loch)").tag(CADShape.Role.hole)
            }
            .pickerStyle(.segmented)

            Picker("Bereich", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            Group {
                switch tab {
                case .size: sizeTab
                case .rotate: rotateTab
                case .shape: shapeTab
                }
            }
            .disabled(shape.isLocked)
            .opacity(shape.isLocked ? 0.5 : 1)

            if shape.isLocked {
                Label("Gesperrt – entsperren, um die Form zu ändern", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onAppear { textDraft = shape.textContent ?? "" }
        .onChange(of: shape.id) {
            textDraft = shape.textContent ?? ""
            if tab == .shape, !hasShapeParameters { tab = .size }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                showingColors = true
            } label: {
                Circle()
                    .fill(shape.role == .hole ? Color(.systemGray3) : Color(shape.color))
                    .frame(width: 30, height: 30)
                    .overlay(Circle().stroke(.secondary.opacity(0.35), lineWidth: 1))
                    .overlay {
                        if shape.role == .hole {
                            Image(systemName: "circle.dashed").font(.caption.weight(.bold)).foregroundStyle(.white)
                        }
                    }
            }
            .accessibilityLabel("Farbe")
            .accessibilityIdentifier("colorSwatchButton")
            .popover(isPresented: $showingColors) {
                CADColorPalette(selected: shape.color) { color in
                    document.updateSelected("Farbe geändert", systemImage: "paintpalette") { $0.color = color }
                }
                .presentationCompactAdaptation(.popover)
            }

            Button(action: onRename) {
                HStack(spacing: 4) {
                    Text(shape.name)
                        .font(.headline)
                        .lineLimit(1)
                    Image(systemName: "pencil")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Umbenennen")

            Spacer(minLength: 4)

            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 2) {
                    headerButton(shape.isLocked ? "lock.fill" : "lock.open", label: shape.isLocked ? "Entsperren" : "Sperren", active: shape.isLocked) {
                        document.toggleLocked(shape.id)
                    }
                    headerButton("plus.square.on.square", label: "Duplizieren") { document.duplicateSelected() }
                    headerButton("trash", label: "Löschen", tint: .red) { document.deleteSelected() }
                    headerButton("xmark", label: "Auswahl aufheben") { document.selectedShapeID = nil }
                }
            }
        }
    }

    private func headerButton(_ systemImage: String, label: String, active: Bool = false, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? Color.accentColor : tint)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .accessibilityLabel(label)
    }

    // MARK: Tabs

    private var sizeTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldRow("Größe (mm)") {
                field("Breite", .width, tint: .red)
                field("Tiefe", .depth, tint: .green)
                field("Höhe", .height, tint: .blue)
                Button {
                    uniformScale.toggle()
                } label: {
                    Image(systemName: uniformScale ? "lock.rectangle.stack.fill" : "lock.rectangle.stack")
                        .foregroundStyle(uniformScale ? Color.accentColor : .secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Seitenverhältnis beibehalten")
                .accessibilityAddTraits(uniformScale ? .isSelected : [])
            }
            fieldRow("Position (mm)") {
                field("X", .positionX, tint: .red)
                field("Y", .positionY, tint: .blue)
                field("Z", .positionZ, tint: .green)
                Button {
                    document.dropSelectedToGround()
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Auf Arbeitsebene legen")
                .accessibilityIdentifier("dropToGroundButton")
            }
        }
    }

    private var rotateTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldRow("Drehung (°)") {
                field("X", .rotationX, tint: .red)
                field("Y", .rotationY, tint: .blue)
                field("Z", .rotationZ, tint: .green)
            }
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Menu {
                        ForEach([CADAxis.x, .y, .z], id: \.self) { axis in
                            Button("\(axis.label) +90°") { document.rotateSelected(axis: axis, byDegrees: 90) }
                            Button("\(axis.label) −90°") { document.rotateSelected(axis: axis, byDegrees: -90) }
                        }
                    } label: {
                        Label("90°", systemImage: "rotate.right")
                    }
                    .accessibilityIdentifier("quickRotateMenu")
                    Menu {
                        ForEach([CADAxis.x, .y, .z], id: \.self) { axis in
                            Button("An \(axis.label) spiegeln") { document.mirrorSelected(axis: axis) }
                        }
                    } label: {
                        Label("Spiegeln", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.glass)
            }
        }
    }

    private var hasShapeParameters: Bool {
        shape.kind == .text || shape.sideCountLabel != nil || shape.kind == .roundedBox || shape.groupedChildren != nil
    }

    private var shapeTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if shape.kind == .text {
                HStack {
                    TextField("Text", text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { document.updateTextSelected(textDraft) }
                    Button("Übernehmen") { document.updateTextSelected(textDraft) }
                        .buttonStyle(.glass)
                }
            }
            if let label = shape.sideCountLabel {
                let current = shape.sides ?? shape.defaultSideCount
                Stepper(
                    "\(label): \(current)",
                    onIncrement: { document.updateSidesSelected(current + 1) },
                    onDecrement: { document.updateSidesSelected(current - 1) }
                )
                .accessibilityIdentifier("polygonSidesStepper")
            }
            if shape.kind == .roundedBox {
                let radius = shape.cornerRadius ?? CADShape.defaultCornerRadius
                Stepper(
                    "Rundung: \(radius.formatted(.number.precision(.fractionLength(1)))) mm",
                    onIncrement: { document.updateCornerRadiusSelected(radius + 0.5) },
                    onDecrement: { document.updateCornerRadiusSelected(radius - 0.5) }
                )
                .accessibilityIdentifier("cornerRadiusStepper")
            }
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button(action: onPattern) {
                        Label("Muster …", systemImage: "square.grid.3x3.square")
                    }
                    .accessibilityIdentifier("patternButton")
                    if shape.groupedChildren != nil {
                        Button {
                            document.ungroupSelected()
                        } label: {
                            Label("Gruppe lösen", systemImage: "square.on.square.dashed")
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.glass)
            }
        }
    }

    // MARK: Fields

    private func fieldRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) { content() }
        }
    }

    private func field(_ label: String, _ field: Field, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(tint)
                .fixedSize()
            TextField(label, value: binding(field), format: .number.precision(.fractionLength(0...1)))
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.done)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .focused(fieldFocus)
                .accessibilityIdentifier("dimensionField.\(field)")
                // Tapping a value selects it, so typing replaces it — like Fusion's value fields.
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                    guard let textField = note.object as? UITextField else { return }
                    DispatchQueue.main.async { textField.selectAll(nil) }
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(maxWidth: .infinity)
    }

    /// One edge length (mm), rotation (degrees) or position (mm) of the selected shape. Each
    /// committed value is one timeline step. With the aspect lock on, changing one edge scales
    /// all three by the same ratio.
    private func binding(_ field: Field) -> Binding<Double> {
        Binding(
            get: {
                guard let shape = document.selectedShape else { return 0 }
                return switch field {
                case .width: Double(shape.worldSize.x)
                case .depth: Double(shape.worldSize.z)
                case .height: Double(shape.worldSize.y)
                case .rotationX: Double(shape.rotationX * 180 / .pi)
                case .rotationY: Double(shape.rotationY * 180 / .pi)
                case .rotationZ: Double(shape.rotationZ * 180 / .pi)
                case .positionX: Double(shape.position.x)
                case .positionY: Double(shape.position.y)
                case .positionZ: Double(shape.position.z)
                }
            },
            set: { newValue in
                let label = switch field {
                case .width, .depth, .height: "Größe geändert"
                case .rotationX, .rotationY, .rotationZ: "Drehung geändert"
                case .positionX, .positionY, .positionZ: "Position geändert"
                }
                let uniform = uniformScale
                document.updateSelected(label) { shape in
                    switch field {
                    case .rotationX: shape.rotationX = Float(newValue) * .pi / 180
                    case .rotationY: shape.rotationY = Float(newValue) * .pi / 180
                    case .rotationZ: shape.rotationZ = Float(newValue) * .pi / 180
                    case .positionX: shape.position.x = Float(newValue)
                    case .positionY: shape.position.y = Float(newValue)
                    case .positionZ: shape.position.z = Float(newValue)
                    case .width, .depth, .height:
                        let target = Float(max(0.5, newValue))
                        let axis = field == .width ? 0 : (field == .height ? 1 : 2)
                        let current = shape.worldSize[axis]
                        guard current > 0 else { return }
                        if uniform {
                            shape.scale *= target / current
                        } else if shape.localSize[axis] > 0 {
                            // Keep the sign: a mirrored shape has a negative scale on that axis.
                            shape.scale[axis] = (shape.scale[axis] < 0 ? -1 : 1) * target / shape.localSize[axis]
                        }
                    }
                }
            }
        )
    }
}

extension CADAxis {
    var label: String {
        switch self {
        case .x: "X"
        case .y: "Y"
        case .z: "Z"
        }
    }
}

/// Preset swatches plus a custom picker (Tinkercad's color panel).
struct CADColorPalette: View {
    let selected: UIColor
    let onSelect: (UIColor) -> Void
    @Environment(\.dismiss) private var dismiss

    static let colors: [UIColor] = [
        UIColor(red: 0.91, green: 0.30, blue: 0.24, alpha: 1), UIColor(red: 0.95, green: 0.61, blue: 0.07, alpha: 1),
        UIColor(red: 0.95, green: 0.77, blue: 0.06, alpha: 1), UIColor(red: 0.60, green: 0.80, blue: 0.20, alpha: 1),
        UIColor(red: 0.18, green: 0.80, blue: 0.44, alpha: 1), UIColor(red: 0.09, green: 0.63, blue: 0.52, alpha: 1),
        UIColor(red: 0.20, green: 0.60, blue: 0.86, alpha: 1), UIColor(red: 0.16, green: 0.50, blue: 0.73, alpha: 1),
        UIColor(red: 0.29, green: 0.32, blue: 0.68, alpha: 1), UIColor(red: 0.61, green: 0.35, blue: 0.71, alpha: 1),
        UIColor(red: 0.83, green: 0.33, blue: 0.61, alpha: 1), UIColor(red: 0.91, green: 0.12, blue: 0.39, alpha: 1),
        UIColor(red: 0.47, green: 0.33, blue: 0.28, alpha: 1), .white, UIColor(white: 0.75, alpha: 1),
        UIColor(white: 0.45, alpha: 1), UIColor(white: 0.15, alpha: 1), .black,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Farbe")
                .font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 10) {
                ForEach(Array(Self.colors.enumerated()), id: \.offset) { _, swatch in
                    Button {
                        onSelect(swatch)
                        dismiss()
                    } label: {
                        Circle()
                            .fill(Color(swatch))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(.secondary.opacity(0.4), lineWidth: 0.5))
                            .overlay(Circle().stroke(.primary, lineWidth: swatch == selected ? 2.5 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            ColorPicker("Eigene Farbe", selection: Binding(
                get: { Color(selected) },
                set: { onSelect(UIColor($0)) }
            ))
        }
        .padding()
        .frame(width: 270)
    }
}
