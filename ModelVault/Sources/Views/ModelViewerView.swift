import SwiftUI
import SceneKit
import simd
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
    @State private var modelRoot: SCNNode?
    @State private var measuring = false
    @State private var sectionEnabled = false
    @State private var sectionAxis = ViewerSection.Axis.height
    @State private var sectionPercent = 50.0
    @State private var sectionFlipped = false
    @State private var sectionBounds: (lower: SIMD3<Float>, upper: SIMD3<Float>)?
    @State private var sectionRenderer = ViewerSection()
    @State private var measurementMode = MeasurementMode.distance
    @State private var pendingMeasurementPoints: [SIMD3<Float>] = []
    @State private var measurementHint: String?
    @State private var measurements: [ViewerMeasurement] = []
    @State private var selectedMeasurementID: Int?
    @State private var nextMeasurementNumber = 1
    @State private var measurementStatus: String?
    @State private var showingMeasurementReports = false
    @State private var measurementReportError: String?
    @State private var measurementScale: Float?
    @State private var cameraNode = ModelViewerView.makeCamera()
    @State private var metrics: ModelMetrics?
    @State private var errorMessage: String?
    @State private var showingEditor = false
    @State private var showingInfo = false
    @State private var wireframe = false
    @State private var autoRotate = UserDefaults.standard.bool(forKey: "viewerAutoRotate")
    @AppStorage(PrintVolume.key) private var printVolume = PrintVolume.standard
    @AppStorage("viewerShowsGrid") private var showsGrid = true
    @AppStorage(PrintSettings.Key.material) private var material: FilamentMaterial = .pla
    @State private var gridSpacingMM: Float?
    @State private var showingColors = false
    @State private var cameraMove: CameraMove?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arPreviewURL: URL?
    @State private var preparingAR = false

    private var current: ModelFile { store.current(model) }

    var body: some View {
        ZStack {
            VaultBackground()

            if let scene {
                studioBackground.transition(.opacity)
                InteractiveModelScene(scene: scene, camera: cameraNode,
                                      move: cameraMove,
                                      measurementRoot: measuring ? modelRoot : nil,
                                      onSurfaceTap: recordMeasurementPoint)
                    .id(ObjectIdentifier(scene))
                    .ignoresSafeArea()
                    .offset(y: -modelLift)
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
                VStack(spacing: 4) {
                    PrintingCube(color: store.paint(for: current).uiColor.map { Color(uiColor: $0) } ?? .accentColor)
                        .frame(width: 170)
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
                Group {
                    if measuring {
                        measurementPanel
                    } else if sectionEnabled {
                        sectionPanel
                    } else if showingColors {
                        colorPanel
                    } else if showingInfo {
                        infoPanel
                    }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.94, anchor: .bottom)))
                bottomBar
            }
            .padding()
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .animation(.spring(duration: 0.38, bounce: 0.18), value: activePanel)
        .sensoryFeedback(.selection, trigger: activePanel)
        .animation(.snappy, value: showsGrid)
        .task(id: model.id) { store.markOpened(model) }
        // Keyed on the modification date too, so saving the design back from the editor
        // ("Original aktualisieren") reloads the updated mesh.
        .task(id: "\(model.id)|\(current.modifiedDate.timeIntervalSince1970)") {
            await loadScene()
        }
        .onChange(of: showsGrid) { applyGridVisibility() }
        .onChange(of: wireframe) { applyDisplayOptions() }
        .onChange(of: store.paint(for: current)) { applyDisplayOptions() }
        .onChange(of: autoRotate) { applyRotation() }
        .onChange(of: sectionAxis) { updateSection() }
        .onChange(of: sectionPercent) { updateSection() }
        .onChange(of: sectionFlipped) { updateSection() }
        .onChange(of: colorScheme) {
            guard let scene else { return }
            recolorGrid(in: scene)
        }
        .fullScreenCover(isPresented: $showingEditor) {
            CADEditorView(baseModel: current)
        }
        .sheet(isPresented: $showingMeasurementReports) {
            MeasurementReportsView(model: current)
        }
        .alert("Messbericht konnte nicht gespeichert werden", isPresented: Binding(
            get: { measurementReportError != nil }, set: { if !$0 { measurementReportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(measurementReportError ?? "")
        }
        .quickLookPreview($arPreviewURL)
    }

    private enum Panel { case none, info, colors, measuring, section }

    private var activePanel: Panel {
        if measuring { return .measuring }
        if sectionEnabled { return .section }
        if showingColors { return .colors }
        return showingInfo ? .info : .none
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
                    FormatBadge(format: current.format)
                    Text(current.formattedSize)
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
                    .symbolEffect(.bounce, value: store.isFavorite(current))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(store.isFavorite(current) ? "Aus Favoriten entfernen" : "Zu Favoriten")

            Menu {
                ModelActionMenuItems(model: current)
                if !store.measurementReports(for: current).isEmpty {
                    Button("Messberichte", systemImage: "list.bullet.rectangle") {
                        showingMeasurementReports = true
                    }
                }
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
        HStack(spacing: 0) {
            dockButton("Infos", "info.circle", active: showingInfo && activePanel == .info) {
                endSection()
                showingInfo.toggle()
                showingColors = false
            }
            .disabled(measuring)
            dockButton("Messen", "ruler", active: measuring, label: measuring ? "Messung beenden" : "Messen") {
                endSection()
                measuring.toggle()
                if measuring {
                    showingInfo = false
                    showingColors = false
                }
                clearMeasurement()
                applyRotation()
            }
            .disabled(measurementScale == nil || modelRoot == nil)
            .accessibilityIdentifier("toggleViewerMeasurement")
            dockButton("Schnitt", "square.split.2x1", active: sectionEnabled, label: sectionEnabled ? "Schnitt beenden" : "Schnitt", action: toggleSection)
                .disabled(sectionBounds == nil || measuring)
                .accessibilityIdentifier("toggleViewerSection")
            dockButton("Farbe", "paintpalette", active: showingColors && activePanel == .colors) {
                endSection()
                showingColors.toggle()
                showingInfo = false
            }
            .disabled(measuring)
            viewMenu
            dockButton("Bearbeiten", "pencil.and.ruler.fill", active: true) { showingEditor = true }
                .disabled(measuring)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: Capsule())
        .disabled(scene == nil)
    }

    private var viewMenu: some View {
        Menu {
            Section("Kamera") {
                ForEach(ViewerAngle.allCases, id: \.self) { angle in
                    Button(angle.title, systemImage: angle.systemImage) { moveCamera(to: angle) }
                }
            }
            Section("Darstellung") {
                Toggle("Druckbett-Raster", systemImage: "grid", isOn: $showsGrid)
                Toggle("Drahtgitter", systemImage: "cube.transparent", isOn: $wireframe)
                Toggle("Automatisch drehen", systemImage: "rotate.3d", isOn: $autoRotate)
                    .disabled(measuring || sectionEnabled)
            }
            Button("In AR ansehen", systemImage: "arkit") { openAR() }
                .disabled(preparingAR)
        } label: {
            dockLabel("Ansicht", preparingAR ? "hourglass" : "view.3d", active: false)
        }
        .tint(.primary)
        .accessibilityLabel("Ansicht")
        .accessibilityHint("Kameraposition, Raster, Drahtgitter und AR")
    }

    private func dockButton(_ title: String, _ systemImage: String, active: Bool, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { dockLabel(title, systemImage, active: active) }
            .buttonStyle(DockButtonStyle())
            .accessibilityLabel(label ?? title)
            .accessibilityAddTraits(active && title != "Bearbeiten" ? .isSelected : [])
    }

    private func dockLabel(_ title: String, _ systemImage: String, active: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .frame(height: 22)
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(active ? Color.accentColor : .primary)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
    }

    /// Filament picker; the choice is saved with the model and also colors its thumbnail.
    private var colorPanel: some View {
        let paint = store.paint(for: current)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Filamentfarbe").font(.headline)
                    Text(paint.isExplicit ? (FilamentColor.resolve(paint.key)?.name ?? "Originalfarben") : "Standard der Bibliothek")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
                Spacer()
                if paint.isExplicit {
                    Button("Zurücksetzen") { store.setFilament(nil, for: current) }
                        .font(.subheadline)
                }
                ColorPicker("Eigene Farbe", selection: Binding(
                    get: { paint.uiColor.map { Color(uiColor: $0) } ?? .gray },
                    set: { store.setFilament(FilamentColor.customKey(for: UIColor($0)), for: current) }
                ), supportsOpacity: false)
                .labelsHidden()
            }
            .padding(.horizontal, 16)
            FilamentSwatches(selectedKey: paint.isExplicit ? paint.key : nil, showsOriginal: true) {
                store.setFilament($0, for: current)
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .clipShape(.rect(cornerRadius: 24))
        .padding(.bottom, 10)
        .animation(.snappy, value: paint)
    }

    private enum MeasurementMode: String, CaseIterable {
        case distance = "Abstand"
        case angle = "Winkel"

        var pointCount: Int { self == .angle ? 3 : 2 }
    }

    private struct ViewerMeasurement: Identifiable {
        let id: Int
        let start: SIMD3<Float>
        let end: SIMD3<Float>
        let vertex: SIMD3<Float>?

        var title: String { "\(vertex == nil ? "Strecke" : "Winkel") \(id)" }

        var color: UIColor {
            let palette: [UIColor] = [.systemOrange, .systemTeal, .systemPurple, .systemPink, .systemBlue]
            return palette[(id - 1) % palette.count]
        }
    }

    private var selectedMeasurement: ViewerMeasurement? {
        measurements.first { $0.id == selectedMeasurementID }
    }

    private var measurementPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Messungen", systemImage: "ruler")
                    .font(.headline)
                Spacer()
                if !pendingMeasurementPoints.isEmpty || selectedMeasurement != nil {
                    Button(action: removeActiveMeasurement) {
                        Image(systemName: "minus.circle")
                            .frame(minWidth: 36, minHeight: 36)
                    }
                    .accessibilityLabel(!pendingMeasurementPoints.isEmpty ? "Punktauswahl verwerfen" : "Ausgewählte Messung entfernen")
                    .accessibilityIdentifier("clearViewerMeasurement")
                }
                if !measurements.isEmpty {
                    Menu {
                        Button("Messbericht speichern", systemImage: "tray.and.arrow.down") { saveMeasurementReport() }
                        Button("Messwerte kopieren", systemImage: "doc.on.doc") { copyMeasurements() }
                        Button("Alle Messungen entfernen", systemImage: "trash", role: .destructive) {
                            clearMeasurement()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(minWidth: 36, minHeight: 36)
                    }
                    .accessibilityLabel("Messoptionen")
                }
            }
            Picker("Messwerkzeug", selection: $measurementMode) {
                ForEach(MeasurementMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: measurementMode) {
                pendingMeasurementPoints = []
                measurementHint = nil
                measurementStatus = nil
                redrawMeasurements()
            }
            if measurements.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(measurements) { measurement in
                            let selected = measurement.id == selectedMeasurementID
                            Button {
                                selectedMeasurementID = measurement.id
                                redrawMeasurements()
                            } label: {
                                Label {
                                    Text(measurement.title)
                                } icon: {
                                    Image(systemName: selected ? "circle.fill" : "circle")
                                        .foregroundStyle(Color(uiColor: measurement.color))
                                }
                            }
                            .buttonStyle(.glass)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("viewerMeasurement.\(measurement.id)")
                        }
                    }
                }
            }
            if let selectedMeasurement {
                Text(measurementValue(selectedMeasurement))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .accessibilityIdentifier("viewerMeasurementResult")
            }
            Text(measurementStatus ?? measurementHint ?? measurementInstruction)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.bottom, 10)
    }

    private var measurementInstruction: String {
        if measurementMode == .angle {
            switch pendingMeasurementPoints.count {
            case 1: return "Tippe auf den Scheitelpunkt."
            case 2: return "Tippe auf den dritten Punkt am Modell."
            default: return "Tippe auf den ersten Punkt des Winkels."
            }
        }
        if !pendingMeasurementPoints.isEmpty { return "Tippe auf den zweiten Punkt am Modell." }
        if measurements.isEmpty { return "Tippe auf den ersten Punkt am Modell." }
        return "Tippe auf das Modell, um eine weitere Strecke zu beginnen."
    }

    private func reading(for measurement: ViewerMeasurement) -> MeasurementReport.Reading? {
        if let vertex = measurement.vertex {
            let first = SIMD3<Double>(measurement.start - vertex)
            let last = SIMD3<Double>(measurement.end - vertex)
            let angle = atan2(simd_length(simd_cross(first, last)), simd_dot(first, last)) * 180 / .pi
            return .init(id: measurement.id, value: angle, unit: .degrees, estimated: false)
        }
        guard let measurementScale else { return nil }
        let mm = Double(simd_distance(measurement.start, measurement.end)) * Double(measurementScale)
        return .init(id: measurement.id, value: mm, unit: .millimeters, estimated: metrics?.unitIsEstimated == true)
    }

    private func measurementValue(_ measurement: ViewerMeasurement) -> String {
        reading(for: measurement)?.formattedValue ?? "–"
    }

    private func saveMeasurementReport() {
        let readings = measurements.compactMap(reading)
        guard !readings.isEmpty else { return }
        let model = current
        let report = MeasurementReport(id: UUID(), createdAt: .now, modelModifiedAt: model.modifiedDate, readings: readings)
        do {
            try store.saveMeasurementReport(report, for: model)
            measurementStatus = "Messbericht gespeichert."
        } catch {
            measurementReportError = error.localizedDescription
        }
    }

    private func copyMeasurements() {
        UIPasteboard.general.string = ([current.displayName] + measurements.map {
            "\($0.title): \(measurementValue($0))"
        }).joined(separator: "\n")
        measurementStatus = "Messwerte kopiert."
    }

    private static let measurementNodeName = "mvMeasurement"

    private func clearMeasurement() {
        pendingMeasurementPoints = []
        measurementHint = nil
        measurements = []
        selectedMeasurementID = nil
        nextMeasurementNumber = 1
        measurementStatus = nil
        redrawMeasurements()
    }

    private func removeActiveMeasurement() {
        if !pendingMeasurementPoints.isEmpty {
            pendingMeasurementPoints = []
        } else if let id = selectedMeasurementID {
            measurements.removeAll { $0.id == id }
            selectedMeasurementID = measurements.last?.id
        }
        measurementHint = nil
        measurementStatus = nil
        redrawMeasurements()
    }

    private func recordMeasurementPoint(_ point: SIMD3<Float>) {
        guard measuring, point.x.isFinite, point.y.isFinite, point.z.isFinite else { return }
        measurementStatus = nil
        measurementHint = nil
        if measurementMode == .angle, let previous = pendingMeasurementPoints.last,
           simd_distance_squared(point, previous) < 1e-10 {
            measurementHint = "Wähle einen anderen Punkt für den Winkelschenkel."
            return
        }
        pendingMeasurementPoints.append(point)
        if pendingMeasurementPoints.count == measurementMode.pointCount {
            let measurement = ViewerMeasurement(id: nextMeasurementNumber,
                                                start: pendingMeasurementPoints[0], end: point,
                                                vertex: measurementMode == .angle ? pendingMeasurementPoints[1] : nil)
            measurements.append(measurement)
            selectedMeasurementID = measurement.id
            pendingMeasurementPoints = []
            nextMeasurementNumber += 1
        }
        redrawMeasurements()
    }

    private func redrawMeasurements() {
        guard let scene else { return }
        scene.rootNode.childNode(withName: Self.measurementNodeName, recursively: false)?.removeFromParentNode()
        guard !measurements.isEmpty || !pendingMeasurementPoints.isEmpty else { return }

        let overlay = SCNNode()
        overlay.name = Self.measurementNodeName

        func addMark(_ geometry: SCNGeometry, at point: SIMD3<Float>, color: UIColor, selected: Bool) -> SCNNode {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = selected ? color : color.withAlphaComponent(0.60)
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            geometry.firstMaterial = material
            let node = SCNNode(geometry: geometry)
            node.name = Self.measurementNodeName
            node.simdPosition = point
            node.renderingOrder = selected ? 51 : 50
            overlay.addChildNode(node)
            return node
        }

        func addSegment(from start: SIMD3<Float>, to end: SIMD3<Float>, color: UIColor, selected: Bool) {
            let delta = end - start
            let length = simd_length(delta)
            guard length > 0.00001 else { return }
            let line = SCNCylinder(radius: selected ? 0.008 : 0.005, height: CGFloat(length))
            addMark(line, at: start + delta / 2, color: color, selected: selected).simdOrientation =
                simd_quatf(from: SIMD3(0, 1, 0), to: delta / length)
        }

        for measurement in measurements {
            let selected = measurement.id == selectedMeasurementID
            let radius: CGFloat = selected ? 0.026 : 0.018
            _ = addMark(SCNSphere(radius: radius), at: measurement.start, color: measurement.color, selected: selected)
            _ = addMark(SCNSphere(radius: radius), at: measurement.end, color: measurement.color, selected: selected)
            if let vertex = measurement.vertex {
                _ = addMark(SCNSphere(radius: radius), at: vertex, color: measurement.color, selected: selected)
                addSegment(from: measurement.start, to: vertex, color: measurement.color, selected: selected)
                addSegment(from: vertex, to: measurement.end, color: measurement.color, selected: selected)
                if selected, let geometry = Self.angleArc(from: measurement.start - vertex, to: measurement.end - vertex) {
                    _ = addMark(geometry, at: vertex, color: measurement.color, selected: true)
                }
            } else {
                addSegment(from: measurement.start, to: measurement.end, color: measurement.color, selected: selected)
            }
        }
        for point in pendingMeasurementPoints {
            _ = addMark(SCNSphere(radius: 0.026), at: point, color: .systemYellow, selected: true)
        }
        if pendingMeasurementPoints.count == 2 {
            addSegment(from: pendingMeasurementPoints[0], to: pendingMeasurementPoints[1], color: .systemYellow, selected: true)
        }
        scene.rootNode.addChildNode(overlay)
    }

    private static func angleArc(from first: SIMD3<Float>, to second: SIMD3<Float>) -> SCNGeometry? {
        let axis = simd_cross(first, second)
        let crossLength = simd_length(axis)
        guard crossLength > 1e-7 else { return nil }
        let u = simd_normalize(first)
        let v = simd_cross(axis / crossLength, u)
        let angle = atan2(crossLength, simd_dot(first, second))
        let radius = min(simd_length(first), simd_length(second)) * 0.32
        let count = 20
        let vertices = (0...count).map { step -> SCNVector3 in
            let t = angle * Float(step) / Float(count)
            let point = radius * (cos(t) * u + sin(t) * v)
            return SCNVector3(point.x, point.y, point.z)
        }
        let indices = (0..<count).flatMap { [UInt16($0), UInt16($0 + 1)] }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                           elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
    }

    private var sectionPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Schnittansicht", systemImage: "square.split.2x1")
                    .font(.headline)
                Spacer()
                Button("Seite wechseln", systemImage: "arrow.left.arrow.right") { sectionFlipped.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .tint(sectionFlipped ? .accentColor : .primary)
                    .accessibilityValue(sectionFlipped ? "Größere Koordinaten sichtbar" : "Kleinere Koordinaten sichtbar")
                    .accessibilityIdentifier("flipViewerSection")
            }
            Picker("Schnittachse", selection: $sectionAxis) {
                ForEach(ViewerSection.Axis.allCases, id: \.self) { axis in
                    Text(axis.rawValue).tag(axis)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("Position").font(.subheadline)
                Spacer()
                Text("\(Int(sectionPercent.rounded())) %")
                    .monospacedDigit()
                    .accessibilityIdentifier("viewerSectionPosition")
            }
            Slider(value: $sectionPercent, in: 0...100) {
                Text("Schnittposition")
            }
            .accessibilityIdentifier("viewerSectionSlider")
        }
        .padding(14)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.bottom, 10)
    }

    private var sectionPosition: Float? {
        guard let sectionBounds else { return nil }
        let index = sectionAxis.index
        let lower = sectionBounds.lower[index]
        let upper = sectionBounds.upper[index]
        return lower + (upper - lower) * Float(sectionPercent / 100)
    }

    /// Picking another tool replaces the section view. (Measuring stays exclusive: leaving it discards the values.)
    private func endSection() {
        if sectionEnabled { toggleSection() }
    }

    private func toggleSection() {
        sectionEnabled.toggle()
        if sectionEnabled {
            showingInfo = false
            showingColors = false
            applyRotation()
            installSection()
        } else {
            sectionRenderer.restore()
            applyRotation()
        }
    }

    private func installSection() {
        guard let modelRoot, let sectionPosition else { return }
        modelRoot.eulerAngles.y = 0
        sectionRenderer.install(on: modelRoot, axis: sectionAxis, position: sectionPosition, flipped: sectionFlipped)
    }

    private func updateSection() {
        guard sectionEnabled, let sectionPosition else { return }
        sectionRenderer.update(axis: sectionAxis, position: sectionPosition, flipped: sectionFlipped)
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
                    Text("Maße geschätzt – \(current.format.displayName)-Dateien speichern keine verlässliche Einheit.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if printVolume.enabled {
                    PrintVolumeStatus(volume: printVolume, modelSize: metrics.sizeMM, estimated: metrics.unitIsEstimated)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { printButtons }
                    VStack(alignment: .leading, spacing: 8) { printButtons }
                }
                printSection(metrics)
                Divider()
                infoRow("Dreiecke", metrics.triangleCount.formatted())
            }
            infoRow("Format", current.format.displayName)
            infoRow("Dateigröße", current.formattedSize)
            infoRow("Geändert", current.modifiedDate.formatted(date: .abbreviated, time: .shortened))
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
    private var printButtons: some View {
        Button("Druckexport vorbereiten", systemImage: "square.and.arrow.up.on.square") {
            perform(.export, current)
        }
        .buttonStyle(.glass)
        let queued = store.isQueued(current)
        Button(queued ? "Auf der Druckliste" : "Druckliste", systemImage: queued ? "checkmark" : "printer") {
            perform(.enqueue, current)
        }
        .contentTransition(.symbolEffect(.replace))
        .buttonStyle(.glass)
        .accessibilityIdentifier("viewerEnqueue")
    }

    @ViewBuilder
    private func printSection(_ metrics: ModelMetrics) -> some View {
        Divider()
        if let check = metrics.edgeCheck {
            Label(check.passed ? "Keine Kantenfehler erkannt" : "Netzfehler erkannt",
                  systemImage: check.passed ? "checkmark.seal" : "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(check.passed ? Color.primary : Color.orange)
                .accessibilityIdentifier("printabilityLabel")
            if check.open > 0 { infoRow("Offene Kanten", check.open.formatted()) }
            if check.nonManifold > 0 { infoRow("Mehrfach belegte Kanten", check.nonManifold.formatted()) }
            if check.inconsistent > 0 { infoRow("Uneinheitlich orientierte Kanten", check.inconsistent.formatted()) }
            if check.degenerate > 0 { infoRow("Dreiecke ohne Fläche", "\(check.degenerate.formatted()) (unkritisch)") }
        } else {
            Label("Kantenprüfung übersprungen", systemImage: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if metrics.volumeMM3 > 0, metrics.edgeCheck?.passed == true {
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
        errorMessage = nil
        do {
            // Load in native units once: measure the real dimensions first, then normalize the
            // same scene into the viewer's ~2 unit box.
            let box = try await store.loadScene(for: current, normalized: false)
            let format = model.format
            let (measured, normalizedScale) = await Task.detached(priority: .userInitiated) {
                let measured = ModelMetrics.measure(scene: box.scene, format: format)
                let normalizedScale = ModelLoader.normalize(scene: box.scene)
                SCNTransaction.flush() // see ModelLoader.loadScene
                return (measured, normalizedScale)
            }.value
            guard !Task.isCancelled else { return }
            metrics = measured
            measurementScale = normalizedScale.flatMap { scale in
                let mm = measured.millimetersPerNativeUnit / scale
                return mm.isFinite && mm > 0 && measured.triangleCount > 0 ? mm : nil
            }
            clearMeasurement()
            sectionRenderer.restore()
            modelRoot = box.scene.rootNode.childNodes.first
            let (lower, upper) = box.scene.rootNode.boundingBox
            sectionBounds = normalizedScale == nil ? nil : (SIMD3(lower.x, lower.y, lower.z), SIMD3(upper.x, upper.y, upper.z))
            StudioLighting.install(in: box.scene)
            addContactShadow(to: box.scene, lower: lower, upper: upper)
            if let metrics {
                gridSpacingMM = addGrid(to: box.scene, sizeMM: metrics.sizeMM)
            }
            // The scene must be complete before the view gets it: SceneKit renders on its own
            // thread, and adding nodes or changing materials while a drag starts could crash.
            applyDisplayOptions()
            if sectionEnabled { installSection() }
            let isFirstLoad = scene == nil
            if isFirstLoad && !reduceMotion && !sectionEnabled { startEntrance() }
            // A reloaded file keeps the viewpoint, but on a camera of its own scene.
            let camera = Self.makeCamera()
            if !isFirstLoad { camera.simdTransform = cameraNode.presentation.simdWorldTransform }
            box.scene.rootNode.addChildNode(camera)
            cameraMove = nil
            cameraNode = camera
            applyRotation()
            withAnimation(.smooth) { scene = box.scene }
        } catch {
            guard !Task.isCancelled else { return }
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

    private func moveCamera(to angle: ViewerAngle) {
        cameraMove = CameraMove(transform: Self.makeCamera(angle).simdTransform, animated: !reduceMotion)
    }

    /// The model turns into place once when it opens.
    private func startEntrance() {
        guard let modelRoot else { return }
        modelRoot.eulerAngles.y = -.pi / 2.4
        modelRoot.scale = SCNVector3(0.82, 0.82, 0.82)
        let turn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.9)
        let grow = SCNAction.scale(to: 1, duration: 0.7)
        for action in [turn, grow] {
            action.timingFunction = { 1 - pow(1 - $0, 4) }
        }
        modelRoot.runAction(.group([turn, grow]), forKey: Self.entranceKey)
    }

    private static let entranceKey = "entrance"

    /// Measuring, cutting and spinning need the model at its real size and angle.
    private func finishEntrance() {
        guard let modelRoot, modelRoot.action(forKey: Self.entranceKey) != nil else { return }
        modelRoot.removeAction(forKey: Self.entranceKey)
        modelRoot.eulerAngles.y = 0
        modelRoot.scale = SCNVector3(1, 1, 1)
    }

    /// A soft contact shadow, so the model stands on the plate instead of floating above it.
    /// Drawn as a gradient because it costs nothing, however many triangles the model has.
    private func addContactShadow(to scene: SCNScene, lower: SCNVector3, upper: SCNVector3) {
        let side = CGSize(width: 256, height: 256)
        let image = UIGraphicsImageRenderer(size: side).image { context in
            let colors = [0.42, 0.30, 0.10, 0].map { UIColor(white: 0, alpha: $0).cgColor }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.4, 0.75, 1]) else { return }
            context.cgContext.drawRadialGradient(gradient, startCenter: CGPoint(x: 128, y: 128), startRadius: 0,
                                                 endCenter: CGPoint(x: 128, y: 128), endRadius: 128, options: [])
        }
        let plane = SCNPlane(width: CGFloat(upper.x - lower.x) * 1.45 + 0.2, height: CGFloat(upper.z - lower.z) * 1.45 + 0.2)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.name = Self.shadowNodeName
        node.eulerAngles.x = -.pi / 2
        node.position.y = lower.y - 0.004
        node.renderingOrder = -1
        scene.rootNode.addChildNode(node)
    }

    private static let shadowNodeName = "mvContactShadow"

    /// Drawn behind the transparent scene, so the model can move without its background moving along.
    private var studioBackground: some View {
        let dark = colorScheme == .dark
        return LinearGradient(
            colors: dark
                ? [Color(red: 0.12, green: 0.135, blue: 0.16), Color(red: 0.05, green: 0.057, blue: 0.07)]
                : [Color(red: 0.975, green: 0.98, blue: 0.985), Color(red: 0.86, green: 0.882, blue: 0.91)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    /// Lifts the model out from behind the color and section panels.
    private var modelLift: CGFloat {
        switch activePanel {
        case .colors: 60
        case .section: 90
        default: 0
        }
    }

    private func applyDisplayOptions() {
        guard let modelRoot else { return }
        ModelPainter.apply(store.paint(for: current), format: current.format, to: modelRoot)
        modelRoot.enumerateHierarchy { node, _ in
            node.geometry?.materials.forEach { $0.fillMode = wireframe ? .lines : .fill }
        }
    }

    private func applyRotation() {
        guard let pivot = modelRoot else { return }
        pivot.removeAction(forKey: "spin")
        if measuring || sectionEnabled { finishEntrance() }
        if autoRotate && !measuring && !sectionEnabled {
            finishEntrance()
            pivot.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 12)), forKey: "spin")
        }
    }

    // MARK: Build plate grid

    private static let gridNodeName = "mvBuildPlateGrid"

    /// Lays a millimeter grid under the model, like a printer's build plate, so its real size
    /// is obvious at a glance. Returns the grid spacing in millimeters.
    private func addGrid(to scene: SCNScene, sizeMM: SIMD3<Float>) -> Float? {
        guard let sectionBounds else { return nil }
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
        let floorY = sectionBounds.lower.y - 0.002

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
        grid.isHidden = !showsGrid
        scene.rootNode.addChildNode(grid)
        return spacingMM
    }

    /// Grid lines are dark on light and light on dark, so they must follow the appearance.
    private func recolorGrid(in scene: SCNScene) {
        let color = colorScheme == .dark ? UIColor.white : UIColor.black
        scene.rootNode.childNode(withName: Self.gridNodeName, recursively: false)?.childNodes.forEach { node in
            guard let material = node.geometry?.firstMaterial, let old = material.diffuse.contents as? UIColor else { return }
            material.diffuse.contents = color.withAlphaComponent(old.cgColor.alpha)
        }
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

/// Springs a little when pressed; the dock's active tool keeps its tint.
private struct DockButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}
