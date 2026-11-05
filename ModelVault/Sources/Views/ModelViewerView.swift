import SwiftUI
import SceneKit
import _SceneKit_SwiftUI
import QuickLook

enum ViewerAngle: CaseIterable {
    case perspective, front, side, top

    var title: String {
        switch self {
        case .perspective: "Perspektive"
        case .front: "Vorne"
        case .side: "Seite"
        case .top: "Oben"
        }
    }

    var systemImage: String {
        switch self {
        case .perspective: "cube"
        case .front: "square"
        case .side: "square.righthalf.filled"
        case .top: "square.bottomhalf.filled"
        }
    }
}

struct ModelViewerView: View {
    /// The model as it was opened; `current` follows later renames.
    let model: ModelFile
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.performModelAction) private var perform
    @Environment(\.colorScheme) private var colorScheme
    @State private var scene: SCNScene?
    @State private var cameraNode = ModelViewerView.makeCamera()
    @State private var metrics: ModelMetrics?
    @State private var errorMessage: String?
    @State private var showingEditor = false
    @State private var showingInfo = false
    @State private var wireframe = false
    @State private var autoRotate = UserDefaults.standard.bool(forKey: "viewerAutoRotate")
    @AppStorage("viewerShowsGrid") private var showsGrid = true
    @AppStorage(PrintSettings.Key.material) private var material: FilamentMaterial = .pla
    @State private var gridSpacingMM: Float?
    @State private var modelColor: Color = .init(white: 0.82)
    @State private var colorOverride = false
    @State private var cameraResetToken = UUID()
    @State private var arPreviewURL: URL?
    @State private var preparingAR = false

    private static let swatches: [Color] = [
        .init(white: 0.82), .init(white: 0.25),
        .init(red: 0.91, green: 0.30, blue: 0.24), .init(red: 0.95, green: 0.61, blue: 0.07),
        .init(red: 0.18, green: 0.80, blue: 0.44), .init(red: 0.20, green: 0.60, blue: 0.86),
        .init(red: 0.61, green: 0.35, blue: 0.71),
    ]

    private var current: ModelFile { store.current(model) }

    var body: some View {
        ZStack {
            VaultBackground()

            if let scene {
                SceneView(scene: scene, pointOfView: cameraNode, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                    .id(cameraResetToken)
                    .ignoresSafeArea()
                    .transition(.opacity)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Modell kann nicht angezeigt werden", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Trotzdem teilen") { perform(.share, current) }
                        .buttonStyle(.glass)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Wird geladen …").font(.subheadline).foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 0) {
                topBar
                if showsGrid, scene != nil, let gridSpacingMM {
                    Label("Raster \(ModelMetrics.format(mm: gridSpacingMM))", systemImage: "grid")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassEffect(.regular, in: Capsule())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
                Spacer()
                if showingInfo {
                    infoPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                bottomBar
            }
            .padding()
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .animation(.snappy, value: showingInfo)
        .animation(.snappy, value: showsGrid)
        .task(id: model.id) { store.markOpened(model) }
        // Keyed on the modification date too, so saving the design back from the editor
        // ("Original aktualisieren") reloads the updated mesh.
        .task(id: "\(model.id)|\(current.modifiedDate.timeIntervalSince1970)") {
            await loadScene()
        }
        .onChange(of: showsGrid) { applyGridVisibility() }
        .onChange(of: wireframe) { applyDisplayOptions() }
        .onChange(of: modelColor) { applyDisplayOptions() }
        .onChange(of: colorOverride) { applyDisplayOptions() }
        .onChange(of: autoRotate) { applyRotation() }
        .onChange(of: colorScheme) { if let scene { applyBackground(to: scene) } }
        .fullScreenCover(isPresented: $showingEditor) {
            CADEditorView(baseModel: current)
        }
        .quickLookPreview($arPreviewURL)
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Zurück")

            VStack(alignment: .leading, spacing: 2) {
                Text(current.displayName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    FormatBadge(format: model.format)
                    Text(model.formattedSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            Button {
                perform(.favorite, current)
            } label: {
                Image(systemName: store.isFavorite(current) ? "star.fill" : "star")
                    .font(.headline)
                    .foregroundStyle(store.isFavorite(current) ? .yellow : .primary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(store.isFavorite(current) ? "Aus Favoriten entfernen" : "Zu Favoriten")

            Menu {
                ModelActionMenuItems(model: current)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Weitere Aktionen")
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Button {
                showingEditor = true
            } label: {
                Label("Bearbeiten", systemImage: "cube.transparent.fill")
                    .font(.headline)
                    .padding(.vertical, 6)
                    .fixedSize()
            }
            .buttonStyle(.glassProminent)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 4) {
                    toolButton("info.circle", active: showingInfo, label: "Infos") { showingInfo.toggle() }
                    toolButton("grid", active: showsGrid, label: "Druckbett-Raster") { showsGrid.toggle() }
                    toolButton("cube", active: wireframe, label: "Drahtgitter") { wireframe.toggle() }
                    Menu {
                        Button {
                            colorOverride = false
                        } label: {
                            Label("Originalfarben", systemImage: colorOverride ? "circle" : "checkmark.circle.fill")
                        }
                        ColorPicker("Eigene Farbe", selection: Binding(
                            get: { modelColor },
                            set: { modelColor = $0; colorOverride = true }
                        ))
                        Divider()
                        ForEach(Array(Self.swatches.enumerated()), id: \.offset) { index, swatch in
                            Button {
                                modelColor = swatch
                                colorOverride = true
                            } label: {
                                Label {
                                    Text("Farbe \(index + 1)")
                                } icon: {
                                    Image(systemName: "circle.fill").foregroundStyle(swatch)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "paintpalette")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(colorOverride ? Color.accentColor : .primary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Farbe")
                    toolButton("rotate.3d", active: autoRotate, label: "Automatisch drehen") { autoRotate.toggle() }
                    Menu {
                        ForEach(ViewerAngle.allCases, id: \.self) { angle in
                            Button {
                                resetCamera(angle)
                            } label: {
                                Label(angle.title, systemImage: angle.systemImage)
                            }
                        }
                    } label: {
                        Image(systemName: "view.3d")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                    } primaryAction: {
                        resetCamera(.perspective)
                    }
                    .tint(.primary)
                    .accessibilityLabel("Ansicht")
                    .accessibilityHint("Tippen setzt die Ansicht zurück, gedrückt halten wählt eine Richtung")
                    toolButton(preparingAR ? "hourglass" : "arkit", active: false, label: "In AR ansehen") { openAR() }
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular, in: Capsule())
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(scene == nil && errorMessage == nil)
    }

    private func toolButton(_ systemImage: String, active: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var infoPanel: some View {
        ViewThatFits(in: .vertical) {
            infoContent
            ScrollView { infoContent }
                .frame(maxHeight: 440)
                .scrollBounceBehavior(.basedOnSize)
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.bottom, 10)
        .frame(maxWidth: 520)
    }

    private var infoContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let metrics {
                HStack(spacing: 10) {
                    dimension("Breite", metrics.sizeMM.x, tint: .red)
                    dimension("Tiefe", metrics.sizeMM.y, tint: .green)
                    dimension("Höhe", metrics.sizeMM.z, tint: .blue)
                }
                if metrics.unitIsEstimated {
                    Text("Maße geschätzt – \(model.format.displayName)-Dateien speichern keine verlässliche Einheit.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                printSection(metrics)
                Divider()
                infoRow("Dreiecke", metrics.triangleCount.formatted())
            }
            infoRow("Format", model.format.displayName)
            infoRow("Dateigröße", model.formattedSize)
            infoRow("Geändert", model.modifiedDate.formatted(date: .abbreviated, time: .shortened))
            infoRow("Speicherort", sourceName)
            if store.hasDesign(current) {
                infoRow("Entwurf", "Bearbeitbar in ModelVault")
            }
            Divider()
            organizeSection
        }
        .padding(16)
    }

    @ViewBuilder
    private func printSection(_ metrics: ModelMetrics) -> some View {
        Divider()
        if let watertight = metrics.isWatertight {
            Label {
                Text(watertight
                     ? "Geschlossenes Modell – bereit für den Slicer"
                     : "\(metrics.openEdges ?? 0) offene Kanten – der Slicer muss Lücken schließen")
                    .font(.subheadline.weight(.medium))
            } icon: {
                Image(systemName: watertight ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(watertight ? .green : .orange)
            }
            .accessibilityIdentifier("printabilityLabel")
        }
        // An open mesh has no well-defined volume, so no estimate rather than a wrong one.
        if metrics.volumeMM3 > 0, metrics.isWatertight != false {
            infoRow("Volumen", (metrics.volumeMM3 / 1000).formatted(.number.precision(.fractionLength(1))) + " cm³")
            let estimate = PrintEstimate.make(volumeMM3: metrics.volumeMM3, surfaceMM2: metrics.surfaceMM2, settings: .current)
            infoRow("Druck (\(material.displayName))", estimateText(estimate))
            Text("Grobe Schätzung mit den Druckeinstellungen aus den Einstellungen.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func estimateText(_ estimate: PrintEstimate) -> String {
        var parts = ["≈ " + estimate.grams.formatted(.number.precision(.fractionLength(estimate.grams < 10 ? 1 : 0))) + " g"]
        if let meters = estimate.filamentMeters {
            parts.append(meters.formatted(.number.precision(.fractionLength(1))) + " m")
        }
        parts.append(estimate.cost.formatted(.currency(code: "EUR")))
        return parts.joined(separator: " · ")
    }

    private var organizeSection: some View {
        let note = store.note(for: current)
        let collections = store.collections(of: current)
        return VStack(alignment: .leading, spacing: 10) {
            if !collections.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(collections) { collection in
                            Label(collection.name, systemImage: "folder.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(collection.color)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(collection.color.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }
            if !note.isEmpty {
                Text(note)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: 10) {
                Button {
                    perform(.editNote, current)
                } label: {
                    Label(note.isEmpty ? "Notiz" : "Notiz bearbeiten", systemImage: "note.text")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass)
                Menu {
                    CollectionMembershipMenu(model: current)
                } label: {
                    Label("Sammlung", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass)
                Spacer(minLength: 0)
            }
        }
    }

    private var sourceName: String {
        guard let id = model.sourceID else { return "ModelVault (auf diesem Gerät)" }
        return store.bookmarkStore.bookmark(for: id)?.displayName ?? "Verknüpfter Ordner"
    }

    private func dimension(_ title: String, _ value: Float, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            Text(ModelMetrics.format(mm: value))
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    // MARK: Scene

    private func loadScene() async {
        do {
            // Load in native units once: measure the real dimensions first, then normalize the
            // same scene into the viewer's ~2 unit box.
            let box = try await store.loadScene(for: current, normalized: false)
            let format = model.format
            metrics = await Task.detached(priority: .userInitiated) {
                let measured = ModelMetrics.measure(scene: box.scene, format: format)
                ModelLoader.normalize(scene: box.scene)
                return measured
            }.value
            applyBackground(to: box.scene)
            if let metrics {
                gridSpacingMM = addGrid(to: box.scene, sizeMM: metrics.sizeMM)
            }
            box.scene.rootNode.addChildNode(cameraNode)
            withAnimation(.smooth) { scene = box.scene }
            applyGridVisibility()
            applyRotation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// SceneKit's automatic camera hugs the model far too closely; this frames the normalized
    /// ~2 unit model from a three-quarter angle with room to spare in portrait and landscape.
    private static func makeCamera(_ angle: ViewerAngle = .perspective) -> SCNNode {
        let camera = SCNCamera()
        camera.projectionDirection = .horizontal
        camera.fieldOfView = 45
        camera.zNear = 0.01
        camera.zFar = 100
        let node = SCNNode()
        node.camera = camera
        let distance: Float = 5.3
        switch angle {
        case .perspective:
            node.position = SCNVector3(3.0, 2.2, 3.8)
            node.look(at: SCNVector3(0, 0, 0))
        case .front:
            node.position = SCNVector3(0, 0, distance)
            node.look(at: SCNVector3(0, 0, 0))
        case .side:
            node.position = SCNVector3(distance, 0, 0)
            node.look(at: SCNVector3(0, 0, 0))
        case .top:
            node.position = SCNVector3(0, distance, 0)
            node.look(at: SCNVector3(0, 0, 0), up: SCNVector3(0, 0, -1), localFront: SCNNode.localFront)
        }
        return node
    }

    private func resetCamera(_ angle: ViewerAngle = .perspective) {
        cameraNode.removeFromParentNode()
        cameraNode = Self.makeCamera(angle)
        scene?.rootNode.addChildNode(cameraNode)
        cameraResetToken = UUID()
    }

    /// SwiftUI's SceneView can't be transparent, so the scene paints a matching soft gradient.
    private func applyBackground(to scene: SCNScene) {
        let dark = colorScheme == .dark
        let top = dark ? UIColor(red: 0.07, green: 0.12, blue: 0.17, alpha: 1) : UIColor(red: 0.90, green: 0.95, blue: 1.0, alpha: 1)
        let bottom = dark ? UIColor(red: 0.10, green: 0.07, blue: 0.14, alpha: 1) : UIColor(red: 0.96, green: 0.95, blue: 0.99, alpha: 1)
        let size = CGSize(width: 8, height: 256)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [top.cgColor, bottom.cgColor] as CFArray,
                locations: [0, 1]
            )!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        scene.background.contents = image
    }

    private func applyDisplayOptions() {
        guard let scene else { return }
        let color = UIColor(modelColor)
        scene.rootNode.enumerateHierarchy { node, _ in
            guard node.name != Self.gridNodeName, let geometry = node.geometry else { return }
            for material in geometry.materials {
                material.fillMode = wireframe ? .lines : .fill
                if colorOverride {
                    if material.value(forKey: "mvOriginalDiffuse") == nil {
                        material.setValue(material.diffuse.contents ?? UIColor.white, forKey: "mvOriginalDiffuse")
                    }
                    material.diffuse.contents = color
                } else if let original = material.value(forKey: "mvOriginalDiffuse") {
                    material.diffuse.contents = original
                }
            }
        }
    }

    private func applyRotation() {
        guard let pivot = scene?.rootNode.childNodes.first else { return }
        pivot.removeAction(forKey: "spin")
        if autoRotate {
            pivot.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 12)), forKey: "spin")
        }
    }

    // MARK: Build plate grid

    private static let gridNodeName = "mvBuildPlateGrid"

    /// Lays a millimeter grid under the model, like a printer's build plate, so its real size
    /// is obvious at a glance. Returns the grid spacing in millimeters.
    private func addGrid(to scene: SCNScene, sizeMM: SIMD3<Float>) -> Float? {
        let largestMM = sizeMM.max()
        guard largestMM > 0 else { return nil }
        // The viewer normalizes the largest side to 2 scene units.
        let unitsPerMM = 2 / largestMM
        let halfExtent: Float = 1.8
        let halfExtentMM = halfExtent / unitsPerMM
        let spacingMM = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000].map(Float.init)
            .first { 2 * halfExtentMM / $0 <= 24 } ?? 10000
        let step = spacingMM * unitsPerMM
        let lineCount = Int(halfExtent / step)
        let floorY = scene.rootNode.boundingBox.min.y - 0.002

        func lines(_ include: (Int) -> Bool) -> SCNGeometry {
            var vertices: [SCNVector3] = []
            let edge = Float(lineCount) * step
            for i in -lineCount...lineCount where include(i) {
                let offset = Float(i) * step
                vertices += [SCNVector3(offset, floorY, -edge), SCNVector3(offset, floorY, edge)]
                vertices += [SCNVector3(-edge, floorY, offset), SCNVector3(edge, floorY, offset)]
            }
            let element = SCNGeometryElement(indices: (0..<Int32(vertices.count)).map { $0 }, primitiveType: .line)
            return SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)], elements: [element])
        }

        func material(alpha: CGFloat) -> SCNMaterial {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = (colorScheme == .dark ? UIColor.white : UIColor.black).withAlphaComponent(alpha)
            material.isDoubleSided = true
            return material
        }

        let grid = SCNNode()
        grid.name = Self.gridNodeName
        let minor = SCNNode(geometry: lines { $0 % 5 != 0 })
        minor.geometry?.firstMaterial = material(alpha: 0.10)
        let major = SCNNode(geometry: lines { $0 % 5 == 0 })
        major.geometry?.firstMaterial = material(alpha: 0.28)
        for node in [minor, major] {
            node.name = Self.gridNodeName
            grid.addChildNode(node)
        }
        scene.rootNode.addChildNode(grid)
        return spacingMM
    }

    private func applyGridVisibility() {
        scene?.rootNode.childNode(withName: Self.gridNodeName, recursively: false)?.isHidden = !showsGrid
    }

    // MARK: AR

    private func openAR() {
        guard !preparingAR else { return }
        preparingAR = true
        Task {
            defer { preparingAR = false }
            do {
                arPreviewURL = try await makeARFile()
            } catch {
                store.showBanner(LibraryBanner(title: "AR-Ansicht nicht möglich", detail: error.localizedDescription, style: .error))
            }
        }
    }

    /// AR Quick Look only understands USDZ, so other formats are converted at real-world scale
    /// (millimeter printing formats → meters) into a temporary file.
    private func makeARFile() async throws -> URL {
        let model = current
        if model.format == .usdz {
            return try await store.shareableURL(for: model)
        }
        let box = try await store.loadScene(for: model, normalized: false)
        let format = model.format
        let name = model.displayName
        return try await Task.detached(priority: .userInitiated) {
            let source = box.scene
            let container = SCNNode()
            for child in source.rootNode.childNodes { container.addChildNode(child) }
            if format.isZUpMillimeter {
                container.scale = SCNVector3(0.001, 0.001, 0.001)
            }
            let arScene = SCNScene()
            arScene.rootNode.addChildNode(container)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AR-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name).appendingPathExtension("usdz")
            guard arScene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
                throw ModelLoaderError.parsingFailed("USDZ konnte nicht erzeugt werden")
            }
            return url
        }.value
    }
}
