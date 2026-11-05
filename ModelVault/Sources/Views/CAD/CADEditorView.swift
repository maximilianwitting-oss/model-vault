import SwiftUI
import SceneKit

/// The CAD workspace: viewport, shape library, inspector and the panels around them.
/// Inspired by Tinkercad (shapes, holes, grouping), Fusion 360 (timeline, patterns, fillets,
/// editable designs) and Blender (outliner, shading modes, orthographic views).
struct CADEditorView: View {
    /// nil for a brand new model, otherwise the library model being edited.
    let baseModel: ModelFile?
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var document = CADDocument()
    @State private var cameraCommand: CADCameraCommand?
    /// Set when the base model has an editable design: saving can then update it in place.
    @State private var designID: UUID?
    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var showingSaveSheet = false
    @State private var showingOutliner = false
    @State private var showingHistory = false
    @State private var showingPattern = false
    @State private var showingTextEntry = false
    @State private var showingDiscardDialog = false
    @State private var renamingShape: CADShape?
    @State private var textEntryDraft = "Text"

    /// One-time onboarding; UserDefaults-backed so UI tests can override it with a launch argument.
    @AppStorage("hasSeenCADEditorIntro") private var hasSeenCADEditorIntro = false
    @State private var showingIntro = false
    @FocusState private var fieldFocused: Bool

    private static let snapOptions: [(label: String, step: Float?)] = [
        ("Aus", nil), ("0,1 mm", 0.1), ("1 mm", 1), ("5 mm", 5), ("10 mm", 10),
    ]

    private var isRegularWidth: Bool { sizeClass == .regular }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                CADSceneView(document: document, cameraCommand: $cameraCommand)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("cadSceneView")

                HStack(alignment: .top, spacing: 12) {
                    viewportControls
                    Spacer(minLength: 0)
                    if isRegularWidth { CADShapePanel(onAdd: add) }
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, isRegularWidth ? 12 : 0)
                .frame(maxHeight: .infinity, alignment: .top)

                VStack {
                    Spacer()
                    bottomPanel
                        .frame(maxWidth: isRegularWidth ? 600 : .infinity)
                        .padding(.horizontal, isRegularWidth ? 0 : 12)
                        .padding(.bottom, 8)
                }

                if isLoading {
                    ProgressView("Entwurf wird geladen …")
                        .padding(20)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .animation(.snappy(duration: 0.28), value: document.selectedShapeID)
            .animation(.snappy(duration: 0.28), value: document.multiSelectedIDs.count >= 2)
            .navigationTitle(baseModel.map { store.current($0).displayName } ?? "Neues Modell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .background { keyboardShortcuts }
            .task { await prepare() }
            .sheet(isPresented: $showingSaveSheet) {
                CADSaveSheet(
                    document: document,
                    original: designID != nil ? baseModel.map { store.current($0) } : nil,
                    suggestedName: baseModel.map { store.current($0).displayName } ?? "Mein Modell",
                    onSave: save
                )
            }
            .sheet(isPresented: $showingIntro, onDismiss: { hasSeenCADEditorIntro = true }) {
                CADIntroSheet()
            }
            .sheet(isPresented: $showingOutliner) {
                CADOutlinerView(document: document)
            }
            .sheet(isPresented: $showingHistory) {
                CADHistoryView(document: document)
            }
            .sheet(isPresented: $showingPattern, onDismiss: { cameraCommand = .fit }) {
                if let shape = document.selectedShape {
                    CADPatternSheet(document: document, shape: shape)
                }
            }
            .sheet(item: $renamingShape) { shape in
                TextPromptSheet(title: "Form umbenennen", initialText: shape.name) { name in
                    document.rename(shape.id, to: name)
                }
            }
            .alert("Text hinzufügen", isPresented: $showingTextEntry) {
                TextField("Text", text: $textEntryDraft)
                Button("Abbrechen", role: .cancel) {}
                Button("Hinzufügen") { document.addTextShape(textEntryDraft) }
            }
            .alert("Fehler", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog("Änderungen verwerfen?", isPresented: $showingDiscardDialog, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) { dismiss() }
                Button("Speichern …") { showingSaveSheet = true }
            } message: {
                Text("Deine Änderungen an diesem Entwurf gehen sonst verloren.")
            }
            .sensoryFeedback(.selection, trigger: document.selectedShapeID)
        }
    }

    // MARK: Layout

    @ViewBuilder
    private var bottomPanel: some View {
        if document.multiSelectedIDs.count >= 2 {
            CADMultiSelectBar(document: document)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let shape = document.selectedShape {
            CADInspector(
                document: document,
                shape: shape,
                fieldFocus: $fieldFocused,
                onRename: { renamingShape = shape },
                onPattern: { showingPattern = true }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !isRegularWidth {
            CADShapeBar(onAdd: add)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Floating left column — views, display, outliner, history, help.
    /// The shape bar only shows with nothing selected; this brings it back in one tap.
    private var showsAddButton: Bool {
        !isRegularWidth && (document.selectedShapeID != nil || document.multiSelectedIDs.count >= 2)
    }

    private var viewportControls: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
            if showsAddButton {
                Button {
                    document.selectedShapeID = nil
                    document.clearMultiSelect()
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.accentColor).interactive(), in: Circle())
                .accessibilityLabel("Form hinzufügen")
                .accessibilityIdentifier("addShapeButton")
                .transition(.scale.combined(with: .opacity))
            }
            VStack(spacing: 2) {
                Menu {
                    Button { cameraCommand = .reset } label: { Label("3D-Ansicht", systemImage: "cube") }
                    Button { cameraCommand = .top } label: { Label("Oben", systemImage: "square.bottomhalf.filled") }
                    Button { cameraCommand = .front } label: { Label("Vorne", systemImage: "square") }
                    Button { cameraCommand = .side } label: { Label("Seite", systemImage: "square.righthalf.filled") }
                    Divider()
                    Button { cameraCommand = .fit } label: { Label("Alles einpassen", systemImage: "arrow.down.left.and.arrow.up.right") }
                    Toggle(isOn: Binding(get: { document.isOrthographic }, set: { document.isOrthographic = $0 })) {
                        Label("Orthografisch", systemImage: "square.3.layers.3d.down.left")
                    }
                } label: {
                    CADIconLabel(systemImage: "view.3d")
                } primaryAction: {
                    cameraCommand = .fit
                }
                .accessibilityLabel("Ansicht")
                .accessibilityHint("Tippen passt alles ein, gedrückt halten wählt eine Richtung")
                .accessibilityIdentifier("cameraViewsMenu")

                Menu {
                    Picker("Darstellung", selection: Binding(get: { document.shading }, set: { document.shading = $0 })) {
                        ForEach(CADShading.allCases, id: \.self) { mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    Divider()
                    Toggle(isOn: Binding(get: { document.showDesignRuler }, set: { document.showDesignRuler = $0 })) {
                        Label("Maßband", systemImage: "ruler")
                    }
                    Picker(selection: Binding(get: { document.snapStep }, set: { document.snapStep = $0 })) {
                        ForEach(Self.snapOptions, id: \.label) { Text($0.label).tag($0.step) }
                    } label: {
                        Label("Einrastraster", systemImage: "square.grid.3x3")
                    }
                    .pickerStyle(.menu)
                } label: {
                    CADIconLabel(systemImage: document.shading.systemImage, isActive: document.shading != .solid || document.showDesignRuler)
                }
                .accessibilityLabel("Darstellung")
                .accessibilityIdentifier("displayMenu")

                CADIconButton(systemImage: "list.bullet.indent", label: "Objekte") { showingOutliner = true }
                    .accessibilityIdentifier("outlinerButton")
                CADIconButton(systemImage: "clock.arrow.circlepath", label: "Verlauf") { showingHistory = true }
                    .accessibilityIdentifier("historyButton")
                CADIconButton(systemImage: "questionmark.circle", label: "Hilfe") { showingIntro = true }
                    .accessibilityIdentifier("editorHelpButton")
            }
            .padding(4)
            .glassEffect(.regular, in: Capsule())
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Abbrechen", role: .cancel) {
                if document.hasUnsavedChanges { showingDiscardDialog = true } else { dismiss() }
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Fertig") { fieldFocused = false }
                .accessibilityIdentifier("keyboardDoneButton")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!document.canUndo)
                .accessibilityLabel("Widerrufen")
            Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!document.canRedo)
                .accessibilityLabel("Wiederholen")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button("Speichern") { showingSaveSheet = true }
                .buttonStyle(.glassProminent)
                .disabled(document.visibleShapes.isEmpty)
                .accessibilityIdentifier("cadSaveButton")
        }
    }

    /// Hardware-keyboard shortcuts on iPad, modelled on desktop CAD apps.
    private var keyboardShortcuts: some View {
        Group {
            Button("Widerrufen") { document.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("Wiederholen") { document.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("Duplizieren") { document.duplicateSelected() }.keyboardShortcut("d", modifiers: .command)
            Button("Löschen") {
                if document.multiSelectedIDs.count >= 2 { document.deleteMultiSelected() } else { document.deleteSelected() }
            }
            .keyboardShortcut(.delete, modifiers: [])
            Button("Alles auswählen") { document.selectAllForMultiSelect() }.keyboardShortcut("a", modifiers: .command)
            Button("Speichern") { if !document.visibleShapes.isEmpty { showingSaveSheet = true } }.keyboardShortcut("s", modifiers: .command)
            Button("Einpassen") { cameraCommand = .fit }.keyboardShortcut("f", modifiers: [])
            Button("Auswahl aufheben") {
                document.selectedShapeID = nil
                document.clearMultiSelect()
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    // MARK: Actions

    private func add(_ kind: CADShape.Kind) {
        if kind.requiresCustomCreation {
            textEntryDraft = "Text"
            showingTextEntry = true
        } else {
            document.addShape(kind)
        }
    }

    private func prepare() async {
        if !hasSeenCADEditorIntro { showingIntro = true }
        guard let baseModel else { return }
        let model = store.current(baseModel)
        if let saved = store.design(for: model) {
            document.load(saved.design)
            designID = saved.id
            cameraCommand = .fit
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let box = try await store.loadScene(for: model, normalized: false)
            document.loadBase(from: box.scene)
            cameraCommand = .fit
        } catch {
            errorMessage = "Das Modell konnte nicht geladen werden: \(error.localizedDescription)"
        }
    }

    /// Writes the merged mesh and the editable design. Returns an error message on failure.
    private func save(name: String, asSTL: Bool, target: CADSaveTarget, scene: SCNScene) async -> String? {
        let design = document.design
        do {
            switch target {
            case .newModel:
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let destination = store.uniqueDocumentsURL(fileName: (trimmed.isEmpty ? "Modell" : trimmed) + (asSTL ? ".stl" : ".usdz"))
                try Self.write(scene, to: destination, asSTL: asSTL)
                await store.attachDesign(design, toModelAt: destination)
            case .replace(let original):
                let model = store.current(original)
                try store.withSecurityScopedAccess(for: model) { url in
                    // Write next to the original first, then swap, so a failed write never
                    // leaves a half-written file in the library.
                    let staging = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                    try Self.write(scene, to: staging, asSTL: model.format == .stl)
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: staging)
                }
                await store.attachDesign(design, id: designID, toModelAt: model.url)
            }
        } catch {
            return "Speichern fehlgeschlagen: \(error.localizedDescription)"
        }
        document.markSaved()
        showingSaveSheet = false
        dismiss()
        return nil
    }

    private static func write(_ scene: SCNScene, to url: URL, asSTL: Bool) throws {
        if asSTL {
            // The editor is Y-up in true millimeters; the exporter turns it Z-up for slicers.
            try STLExporter.write(scene: scene, millimeterScale: 1, to: url)
        } else if !scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
