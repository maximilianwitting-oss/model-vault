import SwiftUI
import SceneKit
import _SceneKit_SwiftUI
import simd

struct ExportPreviewView: View {
    let model: ModelFile
    let sizeMM: SIMD3<Float>
    let scale: Float
    let format: ExportFormat
    @Binding var orientation: ExportOrientation
    @Binding var placement: ExportPlacement
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var preview: Preview?
    @State private var loadError: String?
    @State private var cameraRevision = 0
    @State private var isTopView = false

    private struct Preview {
        let scene: SCNScene
        let model: SCNNode
        let platform: SCNNode
        let origin: SCNNode
        let camera: SCNNode
        let largestDimensionMM: Float
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                viewport
                controls
                Text("Die Auflagefläche dient zur Orientierung.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(VaultBackground())
        .navigationTitle("3D-Exportvorschau")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                dismiss()
            } label: {
                Text("Zum Export")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("closeExportPreview")
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .task { await load() }
        .onChange(of: orientation) { applyOrientation() }
        .onChange(of: placement) { applyOrientation() }
    }

    private var viewport: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 24)
                .fill(Color(.secondarySystemGroupedBackground))
            if let preview {
                SceneView(scene: preview.scene, pointOfView: preview.camera,
                          options: [.allowsCameraControl, .autoenablesDefaultLighting],
                          antialiasingMode: .multisampling4X)
                    .id(cameraRevision)
                    .accessibilityLabel("Interaktive Ansicht des ausgerichteten Modells")
                    .accessibilityIdentifier("exportPreviewScene")

                GlassEffectContainer {
                    HStack {
                        Button {
                            isTopView.toggle()
                            resetCamera()
                        } label: {
                            Label(isTopView ? "Perspektive" : "Von oben", systemImage: isTopView ? "cube" : "square")
                        }
                        Button {
                            isTopView = false
                            resetCamera()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .accessibilityLabel("Kamera zurücksetzen")
                    }
                    .buttonStyle(.glass)
                }
                .padding(10)
            } else if let loadError {
                ContentUnavailableView("Vorschau nicht verfügbar", systemImage: "cube.transparent",
                                       description: Text(loadError))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Vorschau wird geladen …")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 300)
        .clipShape(.rect(cornerRadius: 24))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Ausrichtung", selection: $orientation) {
                ForEach(ExportOrientation.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("previewOrientation")
            Picker("Position", selection: $placement) {
                ForEach(ExportPlacement.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("previewPlacement")
            if placement == .centered || placement == .positiveCorner {
                Label("Markierung: Ursprung der Exportdatei", systemImage: "scope")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            let size = orientation.dimensions(sizeMM) * scale
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { dimensions(size) }
                VStack(alignment: .leading, spacing: 8) { dimensions(size) }
            }
            .accessibilityIdentifier("exportPreviewDimensions")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    @ViewBuilder
    private func dimensions(_ size: SIMD3<Float>) -> some View {
        dimension("Breite", size.x)
        dimension("Tiefe", size.y)
        dimension("Höhe", size.z)
    }

    private func dimension(_ name: String, _ value: Float) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(ModelMetrics.format(mm: value)).font(.headline.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard preview == nil else { return }
        do {
            let largest = max(sizeMM.x, sizeMM.y, sizeMM.z)
            guard largest > 0, largest.isFinite else { throw ModelLoaderError.emptyGeometry }
            let box = try await store.loadScene(for: model)
            guard !Task.isCancelled else { return }
            let scene = SCNScene()
            scene.background.contents = UIColor.secondarySystemGroupedBackground
            let modelNode = SCNNode()
            for child in box.scene.rootNode.childNodes {
                modelNode.addChildNode(child)
            }
            scene.rootNode.addChildNode(modelNode)

            let platform = SCNNode()
            scene.rootNode.addChildNode(platform)
            let marker = SCNSphere(radius: 0.048)
            marker.firstMaterial?.diffuse.contents = UIColor.systemOrange
            marker.firstMaterial?.lightingModel = .constant
            marker.firstMaterial?.readsFromDepthBuffer = false
            let origin = SCNNode(geometry: marker)
            origin.renderingOrder = 10
            scene.rootNode.addChildNode(origin)
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.usesOrthographicProjection = true
            camera.camera?.orthographicScale = 2
            scene.rootNode.addChildNode(camera)
            preview = Preview(scene: scene, model: modelNode, platform: platform, origin: origin, camera: camera,
                              largestDimensionMM: largest)
            applyOrientation()
            resetCamera()
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func applyOrientation() {
        guard let preview else { return }
        let x = orientation.transformScenePoint(SIMD3(1, 0, 0))
        let y = orientation.transformScenePoint(SIMD3(0, 1, 0))
        let z = orientation.transformScenePoint(SIMD3(0, 0, 1))
        let rotation = simd_float3x3(columns: (x, y, z))
        preview.model.simdOrientation = simd_quatf(rotation)

        let size = orientation.dimensions(sizeMM / preview.largestDimensionMM) * 2
        let plate = SCNBox(width: CGFloat(max(size.x + 0.36, 0.8)), height: 0.035,
                           length: CGFloat(max(size.y + 0.36, 0.8)), chamferRadius: 0.012)
        plate.firstMaterial?.diffuse.contents = UIColor.systemTeal.withAlphaComponent(0.30)
        preview.platform.geometry = plate
        preview.platform.position.y = -size.z / 2 - 0.022
        preview.origin.isHidden = placement != .centered && placement != .positiveCorner
        let half = SIMD3(size.x, size.z, size.y) / 2
        preview.origin.simdPosition = -placement.translation(lower: -half, upper: half, depthIsReversed: format == .stl)

    }

    private func resetCamera() {
        guard let preview else { return }
        preview.camera.position = isTopView ? SCNVector3(0, 5, 0) : SCNVector3(3.2, 2.6, 3.7)
        preview.camera.look(at: SCNVector3Zero, up: isTopView ? SCNVector3(0, 0, -1) : SCNVector3(0, 1, 0),
                            localFront: SCNNode.localFront)
        cameraRevision += 1
    }
}
