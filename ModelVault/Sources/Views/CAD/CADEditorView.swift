import SwiftUI
import _SceneKit_SwiftUI

struct CADEditorView: View {
    /// nil for a brand new model, otherwise the library model being extended.
    let baseModel: ModelFile?
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var document = CADDocument()
    @State private var cameraCommand: CADCameraCommand?
    @State private var showingShapeLibrary = true
    @State private var isMerging = false
    @State private var mergedScene: SCNScene?
    @State private var showingSaveSheet = false
    @State private var modelName = "Mein Modell"
    /// USDZ keeps colors for viewing/AR; STL is what slicers want for 3D printing.
    @AppStorage("cadSaveAsSTL") private var saveAsSTL = false
    @State private var errorMessage: String?
    @State private var uniformScale = false
    @State private var showingTextEntry = false
    @State private var textEntryDraft = "Text"
    @State private var textEditDraft = ""
    @State private var showingColorPalette = false
    /// One-time onboarding: the gesture/controls explainer shown the first time the editor
    /// opens (and re-openable via the help button). UserDefaults-backed so UI tests can
    /// override it with a launch argument.
    @AppStorage("hasSeenCADEditorIntro") private var hasSeenCADEditorIntro = false
    @State private var showingIntro = false
    /// Shared focus for all dimension fields, so the keyboard "Fertig" toolbar can resign it.
    @FocusState private var dimensionFieldFocused: Bool

    private enum DimensionAxis {
        case width, depth, height, rotationX, rotationY, rotationZ, positionX, positionY, positionZ
    }

    private static let snapOptions: [(label: String, step: Float?)] = [
        ("Aus", nil), ("0.1 mm", 0.1), ("1 mm", 1), ("5 mm", 5), ("10 mm", 10),
    ]

    /// TinkerCAD-style preset color swatches, shown in the inspector's color popover ahead of
    /// the full custom picker — a curated palette rather than raw iOS system colors, closer in
    /// spirit to TinkerCAD's "Presets" tab (exact hex values aren't published, so this is a
    /// same-structure approximation: saturated hues plus a black-to-white ramp).
    private static let colorPalette: [UIColor] = [
        UIColor(red: 0.91, green: 0.30, blue: 0.24, alpha: 1),
        UIColor(red: 0.95, green: 0.61, blue: 0.07, alpha: 1),
        UIColor(red: 0.95, green: 0.77, blue: 0.06, alpha: 1),
        UIColor(red: 0.60, green: 0.80, blue: 0.20, alpha: 1),
        UIColor(red: 0.18, green: 0.80, blue: 0.44, alpha: 1),
        UIColor(red: 0.09, green: 0.63, blue: 0.52, alpha: 1),
        UIColor(red: 0.20, green: 0.60, blue: 0.86, alpha: 1),
        UIColor(red: 0.16, green: 0.50, blue: 0.73, alpha: 1),
        UIColor(red: 0.29, green: 0.32, blue: 0.68, alpha: 1),
        UIColor(red: 0.61, green: 0.35, blue: 0.71, alpha: 1),
        UIColor(red: 0.83, green: 0.33, blue: 0.61, alpha: 1),
        UIColor(red: 0.91, green: 0.12, blue: 0.39, alpha: 1),
        UIColor(red: 0.47, green: 0.33, blue: 0.28, alpha: 1),
        UIColor.white,
        UIColor(white: 0.75, alpha: 1),
        UIColor(white: 0.45, alpha: 1),
        UIColor(white: 0.15, alpha: 1),
        UIColor.black,
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                CADSceneView(document: document, cameraCommand: $cameraCommand)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("cadSceneView")

                HStack(spacing: 0) {
                    VStack {
                        navControls
                        Spacer()
                    }
                    .padding(.leading)
                    .padding(.top, 8)

                    Spacer()

                    if showingShapeLibrary {
                        shapeLibraryPanel
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }

                VStack {
                    Spacer()
                    if document.multiSelectedIDs.count >= 2 {
                        multiSelectToolbar
                    } else if let selected = document.selectedShape {
                        inspector(for: selected)
                    }
                    if !showingShapeLibrary {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.snappy) { showingShapeLibrary = true }
                            } label: {
                                Label("Formen", systemImage: "square.grid.2x2")
                            }
                            .buttonStyle(.glassProminent)
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.bottom, 12)
            }
            .navigationTitle(baseModel == nil ? "Neues Modell" : "Modell bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen", role: .cancel) { dismiss() }
                }
                // The decimal pad the dimension fields use has no Return key — without this
                // toolbar there is no clean way to put the keyboard away, and it keeps
                // covering the shape panel.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Fertig") { dimensionFieldFocused = false }
                        .accessibilityIdentifier("keyboardDoneButton")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        document.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(!document.canUndo)
                    Button {
                        document.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(!document.canRedo)
                    Button("Speichern") {
                        showingSaveSheet = true
                    }
                    .disabled(document.isEmpty)
                    .accessibilityIdentifier("cadSaveButton")
                }
            }
            .task {
                if !hasSeenCADEditorIntro {
                    showingIntro = true
                }
                if let baseModel {
                    await loadBase(baseModel)
                }
            }
            .sheet(isPresented: $showingSaveSheet) {
                saveSheet
            }
            .sheet(isPresented: $showingIntro, onDismiss: { hasSeenCADEditorIntro = true }) {
                introSheet
            }
            .alert("Fehler", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            ), actions: {
                Button("OK") { errorMessage = nil }
            }, message: {
                Text(errorMessage ?? "")
            })
            .alert("Text hinzufügen", isPresented: $showingTextEntry) {
                TextField("Text", text: $textEntryDraft)
                Button("Abbrechen", role: .cancel) {}
                Button("Hinzufügen") { document.addTextShape(textEntryDraft) }
            }
            .onChange(of: document.selectedShapeID) {
                textEditDraft = document.selectedShape?.textContent ?? ""
            }
        }
    }

    private var navControls: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                Button {
                    cameraCommand = .reset
                } label: {
                    Image(systemName: "house")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("cadCameraHome")
                Button {
                    cameraCommand = .zoomIn
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                Button {
                    cameraCommand = .zoomOut
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                Menu {
                    Button { cameraCommand = .top } label: { Label("Von oben", systemImage: "square") }
                    Button { cameraCommand = .front } label: { Label("Von vorne", systemImage: "rectangle") }
                    Button { cameraCommand = .side } label: { Label("Von der Seite", systemImage: "rectangle.portrait") }
                    Button { cameraCommand = .reset } label: { Label("3D-Ansicht", systemImage: "cube") }
                    Divider()
                    Button { cameraCommand = .fit } label: { Label("Alles einpassen", systemImage: "arrow.down.left.and.arrow.up.right") }
                } label: {
                    Image(systemName: "square.3.layers.3d")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("cameraViewsMenu")
                Button {
                    document.selectAllForMultiSelect()
                } label: {
                    Image(systemName: "checklist")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .disabled(document.shapes.count < 2)
                .accessibilityIdentifier("selectAllButton")
                Menu {
                    ForEach(Self.snapOptions, id: \.label) { option in
                        Button {
                            document.snapStep = option.step
                        } label: {
                            if document.snapStep == option.step {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    Image(systemName: document.snapStep == nil ? "square.grid.3x3" : "square.grid.3x3.fill")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("snapGridMenu")
                Button {
                    document.showDesignRuler.toggle()
                } label: {
                    Image(systemName: document.showDesignRuler ? "ruler.fill" : "ruler")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("rulerToggleButton")
                Button {
                    showingIntro = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("editorHelpButton")
            }
        }
    }

    /// The first-launch controls explainer (also re-openable via the "?" button) — every touch
    /// interaction the editor supports, in one glanceable list.
    private var introSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    introRow(icon: "hand.tap", tint: .blue, title: "Tippen",
                             text: "Wählt eine Form aus. Ein Tipp auf leere Fläche hebt die Auswahl wieder auf.")
                    introRow(icon: "hand.draw", tint: .blue, title: "Ziehen",
                             text: "Verschiebt die ausgewählte Form auf der Arbeitsebene.")
                    introRow(icon: "arrowtriangle.up.fill", tint: .orange, title: "Oranger Kegel",
                             text: "Der Kegel über der Form hebt und senkt sie in der Höhe.")
                    introRow(icon: "square.on.square.dashed", tint: .gray, title: "Weiße Griffe",
                             text: "Die Würfel an den Ecken skalieren Breite und Tiefe, der obere Griff die Höhe.")
                    introRow(icon: "rotate.right", tint: .indigo, title: "Zwei Finger drehen",
                             text: "Rotiert die Form um die Hochachse — exakte Winkel gibst du im Panel unten ein.")
                    introRow(icon: "hand.tap.fill", tint: .purple, title: "Lang drücken",
                             text: "Wählt mehrere Formen für Ausrichten und Gruppieren aus.")
                    introRow(icon: "circle.dashed", tint: .teal, title: "Aussparung (Loch)",
                             text: "Als Loch markierte Formen werden beim Speichern aus den festen Formen herausgeschnitten.")
                    introRow(icon: "square.grid.3x3", tint: .blue, title: "Raster & Ansichten",
                             text: "Links findest du Zoom, Standard-Ansichten, Alles-Auswählen und das Einrast-Raster in Millimetern.")
                    introRow(icon: "ruler", tint: .red, title: "Maßband",
                             text: "Der Lineal-Button blendet die Gesamtmaße deines Modells an den Achsen ein — plus den Abstand der ausgewählten Form vom Nullpunkt.")
                }
                .padding(20)
            }
            .navigationTitle("So funktioniert der Editor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Los geht's") { showingIntro = false }
                        .accessibilityIdentifier("introDismissButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func introRow(icon: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var shapeLibraryPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Formen-Bibliothek")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.snappy) { showingShapeLibrary = false }
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("shapeLibraryCollapseButton")
            }
            .padding(14)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    shapeGridSection(
                        title: "EINFACHE FORMEN",
                        kinds: CADShape.Kind.allCases.filter { !$0.requiresCustomCreation }
                    )
                    shapeGridSection(
                        title: "TEXT & ZAHLEN",
                        kinds: CADShape.Kind.allCases.filter(\.requiresCustomCreation)
                    )
                }
                .padding(.bottom, 20)
            }
        }
        .frame(width: 240)
        .frame(maxHeight: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.trailing)
        .padding(.vertical, 8)
    }

    private func shapeGridSection(title: String, kinds: [CADShape.Kind]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76, maximum: 96), spacing: 10)], spacing: 10) {
                ForEach(kinds, id: \.self) { kind in
                    Button {
                        if kind.requiresCustomCreation {
                            textEntryDraft = "Text"
                            showingTextEntry = true
                        } else {
                            document.addShape(kind)
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: kind.systemImage)
                                .font(.title2)
                            Text(kind.displayName)
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(width: 76, height: 64)
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("shapeButton.\(kind.rawValue)")
                }
            }
            .padding(.horizontal, 14)
        }
    }

    /// Gap between the two selected shapes' bounding boxes along each axis — TinkerCAD's Ruler
    /// helper, shown as a readout rather than an on-canvas measuring stick. `nil` unless exactly
    /// two shapes are multi-selected.
    private var twoShapeDistanceText: String? {
        guard document.multiSelectedIDs.count == 2 else { return nil }
        let ids = Array(document.multiSelectedIDs)
        guard let a = document.shapes.first(where: { $0.id == ids[0] }),
              let b = document.shapes.first(where: { $0.id == ids[1] }) else { return nil }
        let boxA = a.worldBoundingBox()
        let boxB = b.worldBoundingBox()
        func gap(_ axis: KeyPath<SIMD3<Float>, Float>) -> Float {
            max(boxA.min[keyPath: axis] - boxB.max[keyPath: axis], boxB.min[keyPath: axis] - boxA.max[keyPath: axis], 0)
        }
        let gx = gap(\.x), gy = gap(\.y), gz = gap(\.z)
        return String(format: "Abstand: X %.1f mm · Y %.1f mm · Z %.1f mm", gx, gy, gz)
    }

    /// Shown instead of the single-shape inspector once two or more shapes are long-press
    /// multi-selected — TinkerCAD's Align + Group tools.
    private var multiSelectToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(document.multiSelectedIDs.count) Formen ausgewählt")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Fertig") { document.clearMultiSelect() }
                    .font(.caption)
            }

            if let distance = twoShapeDistanceText {
                Text(distance)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        Button("Links") { document.alignSelected(axis: .x, edge: .min) }
                        Button("Mitte") { document.alignSelected(axis: .x, edge: .center) }
                        Button("Rechts") { document.alignSelected(axis: .x, edge: .max) }
                    } label: {
                        Label("X", systemImage: "arrow.left.and.right")
                    }
                    .buttonStyle(.glass)

                    Menu {
                        Button("Unten") { document.alignSelected(axis: .y, edge: .min) }
                        Button("Mitte") { document.alignSelected(axis: .y, edge: .center) }
                        Button("Oben") { document.alignSelected(axis: .y, edge: .max) }
                    } label: {
                        Label("Y", systemImage: "arrow.up.and.down")
                    }
                    .buttonStyle(.glass)

                    Menu {
                        Button("Vorne") { document.alignSelected(axis: .z, edge: .min) }
                        Button("Mitte") { document.alignSelected(axis: .z, edge: .center) }
                        Button("Hinten") { document.alignSelected(axis: .z, edge: .max) }
                    } label: {
                        Label("Z", systemImage: "arrow.up.left.and.down.right")
                    }
                    .buttonStyle(.glass)

                    Button {
                        document.groupSelected()
                    } label: {
                        Label("Gruppieren", systemImage: "square.on.square")
                    }
                    .buttonStyle(.glassProminent)
                }
            }

            Text("Ausrichten legt die Objekte an einer gemeinsamen Kante oder Mitte an · Gruppieren verschmilzt die Auswahl sofort zu einer Form")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func inspector(for shape: CADShape) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(shape.name)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    showingColorPalette = true
                } label: {
                    Circle()
                        .fill(Color(shape.color))
                        .frame(width: 28, height: 28)
                        .overlay(Circle().stroke(.secondary.opacity(0.35), lineWidth: 1))
                }
                .accessibilityIdentifier("colorSwatchButton")
                .popover(isPresented: $showingColorPalette) {
                    colorPalettePopover(for: shape)
                }
                Button {
                    document.deleteSelected()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                Button {
                    document.duplicateSelected()
                } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .buttonStyle(.glass)
            }

            if shape.kind == .text {
                HStack {
                    TextField("Text", text: $textEditDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { document.updateTextSelected(textEditDraft) }
                    Button("Übernehmen") { document.updateTextSelected(textEditDraft) }
                        .buttonStyle(.glass)
                }
            }

            if let sideLabel = shape.sideCountLabel {
                Stepper(
                    "\(sideLabel): \(shape.sides ?? shape.defaultSideCount)",
                    onIncrement: { document.updateSidesSelected((shape.sides ?? shape.defaultSideCount) + 1) },
                    onDecrement: { document.updateSidesSelected((shape.sides ?? shape.defaultSideCount) - 1) }
                )
                .accessibilityIdentifier("polygonSidesStepper")
            }

            Picker("Rolle", selection: Binding(
                get: { shape.role },
                set: { _ in document.toggleSelectedRole() }
            )) {
                Text("Feste Form").tag(CADShape.Role.solid)
                Text("Aussparung (Loch)").tag(CADShape.Role.hole)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 6) {
                HStack {
                    dimensionField("X", axis: .positionX)
                    dimensionField("Y", axis: .positionY)
                    dimensionField("Z", axis: .positionZ)
                    Spacer()
                    Text("Position (mm)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    dimensionField("Breite", axis: .width)
                    dimensionField("Tiefe", axis: .depth)
                    dimensionField("Höhe", axis: .height)
                    Spacer()
                    Toggle("Gleichmäßig", isOn: $uniformScale)
                        .toggleStyle(.button)
                        .font(.caption)
                }
                HStack {
                    dimensionField("Drehung X°", axis: .rotationX)
                    dimensionField("Drehung Y°", axis: .rotationY)
                    dimensionField("Drehung Z°", axis: .rotationZ)
                }
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            document.dropSelectedToGround()
                        } label: {
                            Label("Auf Ebene", systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("dropToGroundButton")
                        Menu {
                            Button("X +90°") { document.rotateSelected(axis: .x, byDegrees: 90) }
                            Button("X −90°") { document.rotateSelected(axis: .x, byDegrees: -90) }
                            Button("Y +90°") { document.rotateSelected(axis: .y, byDegrees: 90) }
                            Button("Y −90°") { document.rotateSelected(axis: .y, byDegrees: -90) }
                            Button("Z +90°") { document.rotateSelected(axis: .z, byDegrees: 90) }
                            Button("Z −90°") { document.rotateSelected(axis: .z, byDegrees: -90) }
                        } label: {
                            Label("90° drehen", systemImage: "rotate.right")
                        }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("quickRotateMenu")
                        if shape.groupedChildren != nil {
                            Button("Gruppierung aufheben") { document.ungroupSelected() }
                                .buttonStyle(.glass)
                        }
                    }
                    .font(.caption)
                }
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button("Spiegeln X") { document.mirrorSelected(axis: .x) }
                            .buttonStyle(.glass)
                        Button("Spiegeln Y") { document.mirrorSelected(axis: .y) }
                            .buttonStyle(.glass)
                        Button("Spiegeln Z") { document.mirrorSelected(axis: .z) }
                            .buttonStyle(.glass)
                    }
                    .font(.caption)
                }
            }

            Text("Ziehen verschiebt · Oranger Kegel hebt und senkt · Weiße Griffe skalieren Ecken und Höhe · Zwei Finger drehen · Lang drücken für Mehrfachauswahl")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    /// TinkerCAD's color panel: a grid of preset swatches plus a "Custom" fallback — shown as a
    /// popover from the inspector's color circle instead of the bare system `ColorPicker`.
    private func colorPalettePopover(for shape: CADShape) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vorlagen")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 10) {
                ForEach(Array(Self.colorPalette.enumerated()), id: \.offset) { _, swatch in
                    Button {
                        setColor(swatch)
                        showingColorPalette = false
                    } label: {
                        Circle()
                            .fill(Color(swatch))
                            .frame(width: 30, height: 30)
                            .overlay(
                                Circle().stroke(.primary, lineWidth: swatch == shape.color ? 2 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            ColorPicker("Eigene Farbe", selection: Binding(
                get: { Color(shape.color) },
                set: { setColor(UIColor($0)) }
            ))
        }
        .padding()
        .frame(width: 260)
    }

    private func setColor(_ color: UIColor) {
        guard var updated = document.selectedShape else { return }
        updated.color = color
        document.selectedShape = updated
    }

    private func dimensionField(_ label: String, axis: DimensionAxis) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField("", value: dimensionBinding(axis), format: .number.precision(.fractionLength(0...1)))
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .frame(width: 62)
                .accessibilityIdentifier("dimensionField.\(axis)")
                .focused($dimensionFieldFocused)
        }
    }

    /// Reads/writes one edge length (in mm) or one rotation axis (in degrees) of the selected
    /// shape. With `uniformScale` on, changing any single dimension rescales all three axes by
    /// the same ratio instead of just the one being edited.
    private func dimensionBinding(_ axis: DimensionAxis) -> Binding<Double> {
        Binding(
            get: {
                guard let shape = document.selectedShape else { return 0 }
                switch axis {
                case .width: return Double(shape.worldSize.x)
                case .depth: return Double(shape.worldSize.z)
                case .height: return Double(shape.worldSize.y)
                case .rotationX: return Double(shape.rotationX * 180 / .pi)
                case .rotationY: return Double(shape.rotationY * 180 / .pi)
                case .rotationZ: return Double(shape.rotationZ * 180 / .pi)
                case .positionX: return Double(shape.position.x)
                case .positionY: return Double(shape.position.y)
                case .positionZ: return Double(shape.position.z)
                }
            },
            set: { newValue in
                guard var shape = document.selectedShape else { return }
                switch axis {
                case .rotationX: shape.rotationX = Float(newValue) * .pi / 180
                case .rotationY: shape.rotationY = Float(newValue) * .pi / 180
                case .rotationZ: shape.rotationZ = Float(newValue) * .pi / 180
                case .positionX: shape.position.x = Float(newValue)
                case .positionY: shape.position.y = Float(newValue)
                case .positionZ: shape.position.z = Float(newValue)
                case .width, .depth, .height:
                    let target = Float(max(0.5, newValue))
                    if uniformScale {
                        let current: Float
                        switch axis {
                        case .width: current = shape.worldSize.x
                        case .depth: current = shape.worldSize.z
                        case .height: current = shape.worldSize.y
                        default: current = 1
                        }
                        guard current > 0 else { return }
                        shape.scale *= (target / current)
                    } else {
                        switch axis {
                        case .width where shape.localSize.x > 0: shape.scale.x = target / shape.localSize.x
                        case .depth where shape.localSize.z > 0: shape.scale.z = target / shape.localSize.z
                        case .height where shape.localSize.y > 0: shape.scale.y = target / shape.localSize.y
                        default: break
                        }
                    }
                }
                document.selectedShape = shape
            }
        )
    }

    private var saveSheet: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Modellname", text: $modelName)
                        .accessibilityIdentifier("cadModelNameField")
                }
                Section {
                    Picker("Format", selection: $saveAsSTL) {
                        Text("USDZ").tag(false)
                        Text("STL").tag(true)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Format")
                } footer: {
                    Text(saveAsSTL
                         ? "STL öffnet sich direkt in Bambu Studio, PrusaSlicer oder Cura – ideal für den 3D-Druck. Farben gehen dabei verloren."
                         : "USDZ behält die Farben und lässt sich in AR ansehen. Für den Druck kannst du später jederzeit als STL exportieren.")
                }
                Section {
                    if isMerging {
                        HStack {
                            ProgressView()
                            Text("Formen werden verschmolzen …")
                        }
                    } else if let mergedScene {
                        SceneView(scene: mergedScene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                            .frame(height: 240)
                    } else {
                        Button("Vorschau berechnen") {
                            Task { await computeMergedPreview() }
                        }
                    }
                } footer: {
                    Text("Feste Formen werden vereinigt, Aussparungen anschließend herausgeschnitten — wie bei TinkerCAD. Maße bleiben in Millimetern erhalten.")
                }
            }
            .navigationTitle("Speichern")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { showingSaveSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") {
                        Task { await saveMergedModel() }
                    }
                    .disabled(isMerging)
                    .accessibilityIdentifier("cadSaveConfirm")
                }
            }
            .task {
                if mergedScene == nil { await computeMergedPreview() }
            }
        }
    }

    private func computeMergedPreview() async {
        isMerging = true
        defer { isMerging = false }
        let shapes = document.shapes
        let polygons = await Task.detached(priority: .userInitiated) {
            shapes.mergedPolygons()
        }.value
        guard !polygons.isEmpty else {
            errorMessage = "Es gibt keine feste Form zum Speichern."
            return
        }
        // Deliberately NOT normalized — this editor works in true millimeters, and the saved
        // file must keep its authored dimensions (SceneKit auto-frames a camera-less scene
        // regardless of absolute scale, so the small preview below still looks right).
        let scene = SCNScene()
        scene.rootNode.addChildNode(SCNNode(geometry: polygons.toSCNGeometry()))
        mergedScene = scene
    }

    private func saveMergedModel() async {
        if mergedScene == nil {
            await computeMergedPreview()
        }
        guard let mergedScene else { return }

        let trimmedName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (trimmedName.isEmpty ? "Modell" : trimmedName) + (saveAsSTL ? ".stl" : ".usdz")
        let destination = store.uniqueDocumentsURL(fileName: fileName)

        if saveAsSTL {
            do {
                // The editor is Y-up in true millimeters; the exporter turns it Z-up for slicers.
                try STLExporter.write(scene: mergedScene, millimeterScale: 1, to: destination)
            } catch {
                errorMessage = "Speichern fehlgeschlagen: \(error.localizedDescription)"
                return
            }
        } else {
            let success = mergedScene.write(to: destination, options: nil, delegate: nil, progressHandler: nil)
            guard success else {
                errorMessage = "Speichern fehlgeschlagen."
                return
            }
        }
        showingSaveSheet = false
        await store.rescan()
        dismiss()
    }

    private func loadBase(_ model: ModelFile) async {
        let scene = store.withSecurityScopedAccess(for: model) { url in
            try? ModelLoader.loadScene(from: url, format: model.format, normalized: false)
        }
        guard let scene else {
            errorMessage = "Das Modell konnte nicht geladen werden."
            return
        }
        document.loadBase(from: scene)
    }
}
