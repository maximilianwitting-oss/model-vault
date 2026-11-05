import SwiftUI
import SceneKit
import _SceneKit_SwiftUI

/// How the editor writes its result back to the library.
enum CADSaveTarget: Hashable {
    /// A new library file.
    case newModel
    /// Replaces the file the editor was opened from (only offered for models with a design).
    case replace(ModelFile)
}

/// Merges the design (solids ∪, holes cut out), previews it and saves the model plus its
/// editable design.
struct CADSaveSheet: View {
    let document: CADDocument
    /// The library model the design came from, if it can be updated in place.
    let original: ModelFile?
    let onSave: (_ name: String, _ asSTL: Bool, _ target: CADSaveTarget, _ scene: SCNScene) async -> String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cadSaveAsSTL") private var saveAsSTL = false
    @State private var name: String
    @State private var target: CADSaveTarget
    @State private var mergedScene: SCNScene?
    @State private var isMerging = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(document: CADDocument, original: ModelFile?, suggestedName: String,
         onSave: @escaping (String, Bool, CADSaveTarget, SCNScene) async -> String?) {
        self.document = document
        self.original = original
        self.onSave = onSave
        _name = State(initialValue: suggestedName)
        _target = State(initialValue: original.map(CADSaveTarget.replace) ?? .newModel)
    }

    private var isReplacing: Bool {
        if case .replace = target { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                if let original {
                    Section {
                        Picker("Speichern", selection: $target) {
                            Text("Original aktualisieren").tag(CADSaveTarget.replace(original))
                            Text("Als neues Modell").tag(CADSaveTarget.newModel)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    } footer: {
                        Text(isReplacing
                             ? "„\(original.displayName)“ wird mit deinen Änderungen überschrieben."
                             : "Das Original bleibt unverändert.")
                    }
                }
                if !isReplacing {
                    Section("Name") {
                        TextField("Modellname", text: $name)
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
                             ? "STL öffnet sich direkt in Bambu Studio, PrusaSlicer oder Cura. Farben gehen dabei verloren."
                             : "USDZ behält die Farben und lässt sich in AR ansehen. Für den Druck kannst du jederzeit als STL exportieren.")
                    }
                }
                Section {
                    ZStack {
                        if let mergedScene {
                            SceneView(scene: mergedScene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                        } else if isMerging {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text("Formen werden verschmolzen …").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text("Vorschau")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Feste Formen werden vereinigt, Aussparungen herausgeschnitten. Die Maße bleiben in Millimetern erhalten, und der Entwurf bleibt in ModelVault weiter bearbeitbar.")
                        if document.hiddenShapeCount > 0 {
                            Label("\(document.hiddenShapeCount) ausgeblendete Formen werden nicht mitgespeichert.", systemImage: "eye.slash")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Speichern")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Fertig", action: save)
                            .fontWeight(.semibold)
                            .disabled(isMerging || mergedScene == nil)
                            .accessibilityIdentifier("cadSaveConfirm")
                    }
                }
            }
            .task { await merge() }
        }
    }

    private func merge() async {
        isMerging = true
        defer { isMerging = false }
        let shapes = document.visibleShapes
        let polygons = await Task.detached(priority: .userInitiated) { shapes.mergedPolygons() }.value
        guard !polygons.isEmpty else {
            errorMessage = "Es gibt keine sichtbare feste Form zum Speichern."
            return
        }
        // Deliberately not normalized: the file keeps true millimeters.
        let scene = SCNScene()
        scene.rootNode.addChildNode(SCNNode(geometry: polygons.toSCNGeometry()))
        mergedScene = scene
    }

    private func save() {
        guard let mergedScene else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            if let error = await onSave(name, saveAsSTL, target, mergedScene) {
                errorMessage = error
            }
        }
    }
}

/// The controls explainer shown on the first editor launch and from the help button.
struct CADIntroSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("Bedienung") {
                        row("hand.tap", .blue, "Tippen", "Wählt eine Form aus. Ein Tipp auf leere Fläche hebt die Auswahl auf und zeigt wieder die Formen.")
                        row("hand.draw", .blue, "Ziehen", "Verschiebt die ausgewählte Form auf der Arbeitsebene. Auf leerer Fläche drehst du die Ansicht.")
                        row("arrowtriangle.up.fill", .orange, "Oranger Kegel", "Der Kegel über der Form hebt und senkt sie in der Höhe.")
                        row("square.on.square.dashed", .gray, "Weiße Griffe", "Die Würfel an den Ecken skalieren Breite und Tiefe, der obere Griff die Höhe.")
                        row("rotate.right", .indigo, "Zwei Finger", "Drehen rotiert die Form, Auseinanderziehen skaliert sie oder zoomt die Ansicht.")
                        row("hand.tap.fill", .purple, "Lang drücken", "Wählt mehrere Formen für Ausrichten, Gruppieren und Löschen aus.")
                    }
                    group("Werkzeuge") {
                        row("circle.dashed", .teal, "Aussparung (Loch)", "Löcher werden beim Speichern und Gruppieren aus den festen Formen herausgeschnitten.")
                        row("square.grid.3x3.square", .pink, "Muster", "Erzeugt Reihen oder Kreise aus Kopien, z. B. für Schraubenlöcher.")
                        row("list.bullet.indent", .green, "Objekte", "Alle Formen als Liste: auswählen, umbenennen, ausblenden und sperren.")
                        row("clock.arrow.circlepath", .orange, "Verlauf", "Jeder Schritt mit Namen. Tippe einen an, um dorthin zurückzuspringen.")
                        row("cube.transparent", .indigo, "Ansicht", "Standardansichten, orthografische Kamera, Röntgen- und Drahtgitter-Darstellung, Raster und Maßband.")
                    }
                    group("Speichern") {
                        row("pencil.and.ruler", .blue, "Bleibt bearbeitbar", "Deine Formen werden mitgespeichert. „Bearbeiten“ öffnet später wieder den Entwurf statt eines starren Netzes.")
                    }
                }
                .padding(20)
            }
            .navigationTitle("So funktioniert der Editor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Los geht's") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("introDismissButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    private func row(_ icon: String, _ tint: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
