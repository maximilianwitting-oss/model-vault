import SwiftUI
import SceneKit
import simd

enum CADCameraCommand: Equatable {
    case reset, zoomIn, zoomOut
}

/// A hand-rolled touch surface (not the declarative `SceneView`) because the CAD editor needs to
/// disambiguate "drag/pinch/rotate the selected shape" from "orbit/zoom the camera" based on
/// exactly where a gesture starts — something `.allowsCameraControl` can't do.
struct CADSceneView: UIViewRepresentable {
    let document: CADDocument
    @Binding var cameraCommand: CADCameraCommand?

    func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView()
        scnView.backgroundColor = .clear
        scnView.antialiasingMode = .multisampling4X
        scnView.scene = context.coordinator.makeScene()
        context.coordinator.scnView = scnView

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let rotation = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleRotation(_:)))
        pan.maximumNumberOfTouches = 1
        [tap, longPress, pan, pinch, rotation].forEach { $0.delegate = context.coordinator; scnView.addGestureRecognizer($0) }

        return scnView
    }

    func updateUIView(_ scnView: SCNView, context: Context) {
        context.coordinator.document = document
        context.coordinator.syncNodes()

        if let command = cameraCommand {
            context.coordinator.apply(command)
            DispatchQueue.main.async { cameraCommand = nil }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var document: CADDocument
        weak var scnView: SCNView?
        private var shapeNodesByID: [UUID: SCNNode] = [:]
        private var shapesRoot = SCNNode()
        private var dimensionNode: SCNNode?

        private static let defaultYaw: Float = -.pi / 4
        private static let defaultPitch: Float = -0.5
        private static let defaultDistance: Float = 260

        private var yaw: Float = Coordinator.defaultYaw
        private var pitch: Float = Coordinator.defaultPitch
        private var distance: Float = Coordinator.defaultDistance

        private var dragShapeID: UUID?
        private var pinchShapeID: UUID?
        private var pinchStartScale: SIMD3<Float>?
        private var rotateStartAngle: Float?

        init(document: CADDocument) {
            self.document = document
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            !(gestureRecognizer is UITapGestureRecognizer) && !(otherGestureRecognizer is UITapGestureRecognizer)
        }

        func makeScene() -> SCNScene {
            let scene = SCNScene()

            scene.rootNode.addChildNode(CADSceneView.makeGridNode())
            scene.rootNode.addChildNode(shapesRoot)

            let rig = SCNNode()
            rig.name = "cameraRig"
            let cameraNode = SCNNode()
            cameraNode.name = "camera"
            let camera = SCNCamera()
            camera.fieldOfView = 45
            camera.zNear = 1
            camera.zFar = 3000
            cameraNode.camera = camera
            cameraNode.position = SCNVector3(0, 0, distance)
            rig.addChildNode(cameraNode)
            rig.eulerAngles = SCNVector3(pitch, yaw, 0)
            scene.rootNode.addChildNode(rig)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 1000
            key.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 4, 0)
            scene.rootNode.addChildNode(key)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 500
            scene.rootNode.addChildNode(ambient)

            return scene
        }

        func apply(_ command: CADCameraCommand) {
            switch command {
            case .reset:
                yaw = Coordinator.defaultYaw
                pitch = Coordinator.defaultPitch
                distance = Coordinator.defaultDistance
            case .zoomIn:
                distance = max(60, distance * 0.75)
            case .zoomOut:
                distance = min(900, distance * 1.3)
            }
            updateCameraTransform()
        }

        /// Rebuilds shape nodes to match `document.shapes` (cheap per-shape preview, not a
        /// boolean merge) and refreshes the selection highlight.
        func syncNodes() {
            let currentIDs = Set(document.shapes.map(\.id))
            for (id, node) in shapeNodesByID where !currentIDs.contains(id) {
                node.removeFromParentNode()
                shapeNodesByID.removeValue(forKey: id)
            }
            for shape in document.shapes {
                let node: SCNNode
                if let existing = shapeNodesByID[shape.id] {
                    node = existing
                } else {
                    node = shape.makePreviewNode()
                    shapesRoot.addChildNode(node)
                    shapeNodesByID[shape.id] = node
                }
                node.simdPosition = shape.position
                node.simdOrientation = shape.orientation
                node.simdScale = shape.scale
                node.opacity = shape.role == .hole ? 0.45 : 0.92
                let isMultiSelected = document.multiSelectedIDs.contains(shape.id)
                let isSelected = shape.id == document.selectedShapeID
                let highlight: UIColor = isMultiSelected
                    ? UIColor.systemOrange.withAlphaComponent(0.45)
                    : (isSelected ? UIColor.white.withAlphaComponent(0.35) : UIColor.black)
                node.geometry?.firstMaterial?.emission.contents = highlight
            }

            dimensionNode?.removeFromParentNode()
            dimensionNode = nil
            if let selectedID = document.selectedShapeID, let shape = document.shapes.first(where: { $0.id == selectedID }) {
                let overlay = CADDimensionOverlay.makeNode(for: shape)
                shapesRoot.addChildNode(overlay)
                dimensionNode = overlay
            }
        }

        @objc func handleTap(_ gr: UITapGestureRecognizer) {
            guard let scnView else { return }
            let point = gr.location(in: scnView)
            let hits = scnView.hitTest(point, options: nil)
            if let id = hits.first.flatMap({ UUID(uuidString: $0.node.name ?? "") }) {
                document.selectedShapeID = id
            } else {
                document.selectedShapeID = nil
            }
        }

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard gr.state == .began, let scnView else { return }
            let point = gr.location(in: scnView)
            let hits = scnView.hitTest(point, options: nil)
            guard let id = hits.first.flatMap({ UUID(uuidString: $0.node.name ?? "") }) else { return }
            document.toggleMultiSelect(id)
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let scnView else { return }
            let point = gr.location(in: scnView)

            switch gr.state {
            case .began:
                let hits = scnView.hitTest(point, options: nil)
                let hitID = hits.first.flatMap { UUID(uuidString: $0.node.name ?? "") }
                dragShapeID = (hitID == document.selectedShapeID) ? hitID : nil
                if dragShapeID != nil { document.pushUndo() }
            case .changed:
                if let id = dragShapeID, let shape = shape(for: id) {
                    if let world = groundPoint(for: point, in: scnView, planeY: shape.position.y) {
                        let step = document.snapStep
                        let x = CADDocument.snapped(world.x, to: step)
                        let z = CADDocument.snapped(world.z, to: step)
                        update(id) { $0.position.x = x; $0.position.z = z }
                    }
                } else {
                    let translation = gr.translation(in: scnView)
                    yaw += Float(translation.x) * 0.005
                    pitch = max(-1.3, min(1.3, pitch - Float(translation.y) * 0.005))
                    gr.setTranslation(.zero, in: scnView)
                    updateCameraTransform()
                }
            default:
                dragShapeID = nil
            }
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            guard let scnView else { return }
            switch gr.state {
            case .began:
                let point = gr.location(in: scnView)
                let hits = scnView.hitTest(point, options: nil)
                let hitID = hits.first.flatMap { UUID(uuidString: $0.node.name ?? "") }
                if hitID == document.selectedShapeID, let id = hitID, let shape = shape(for: id) {
                    pinchShapeID = id
                    pinchStartScale = shape.scale
                    document.pushUndo()
                } else {
                    pinchShapeID = nil
                }
            case .changed:
                if let id = pinchShapeID, let start = pinchStartScale {
                    let factor = Float(gr.scale)
                    update(id) { $0.scale = start * max(0.05, factor) }
                } else {
                    distance = max(60, min(900, distance / Float(gr.scale)))
                    gr.scale = 1
                    updateCameraTransform()
                }
            default:
                pinchShapeID = nil
                pinchStartScale = nil
            }
        }

        @objc func handleRotation(_ gr: UIRotationGestureRecognizer) {
            guard let id = document.selectedShapeID else { return }
            switch gr.state {
            case .began:
                rotateStartAngle = shape(for: id)?.rotationY
                document.pushUndo()
            case .changed:
                if let start = rotateStartAngle {
                    var angle = start + Float(gr.rotation)
                    // Soft-snap to 15° increments when Snap Grid is on — TinkerCAD's rotate
                    // handles click to common angles but still allow fine control in between by
                    // only pulling within a small threshold, not clamping the whole gesture.
                    if document.snapStep != nil {
                        let step: Float = .pi / 12
                        let nearest = (angle / step).rounded() * step
                        if abs(angle - nearest) < (2 * .pi / 180) { angle = nearest }
                    }
                    update(id) { $0.rotationY = angle }
                }
            default:
                rotateStartAngle = nil
            }
        }

        private func shape(for id: UUID) -> CADShape? {
            document.shapes.first { $0.id == id }
        }

        private func update(_ id: UUID, _ mutate: (inout CADShape) -> Void) {
            guard let index = document.shapes.firstIndex(where: { $0.id == id }) else { return }
            mutate(&document.shapes[index])
        }

        private func groundPoint(for screenPoint: CGPoint, in scnView: SCNView, planeY: Float) -> SIMD3<Float>? {
            let near = scnView.unprojectPoint(SCNVector3(Float(screenPoint.x), Float(screenPoint.y), 0)).simd
            let far = scnView.unprojectPoint(SCNVector3(Float(screenPoint.x), Float(screenPoint.y), 1)).simd
            let dir = far - near
            guard abs(dir.y) > 1e-6 else { return nil }
            let t = (planeY - near.y) / dir.y
            guard t.isFinite else { return nil }
            return near + dir * t
        }

        private func updateCameraTransform() {
            guard let rig = scnView?.scene?.rootNode.childNode(withName: "cameraRig", recursively: false) else { return }
            rig.eulerAngles = SCNVector3(pitch, yaw, 0)
            rig.childNode(withName: "camera", recursively: false)?.position = SCNVector3(0, 0, distance)
        }
    }

    /// A millimeter grid — minor lines every 10mm, brighter major lines every 50mm with a
    /// couple of "50"/"100" tick labels along the front-right edge so scale is legible at a
    /// glance, matching how TinkerCAD labels its "Arbeitsebene".
    private static func makeGridNode(extent: Float = 100, minorStep: Float = 10, majorStep: Float = 50) -> SCNNode {
        let root = SCNNode()

        var minorVertices: [SCNVector3] = []
        var majorVertices: [SCNVector3] = []
        var i = -extent
        while i <= extent + 0.001 {
            let isMajor = abs(i.truncatingRemainder(dividingBy: majorStep)) < 0.001
            var target = isMajor ? majorVertices : minorVertices
            target.append(contentsOf: [
                SCNVector3(i, 0, -extent), SCNVector3(i, 0, extent),
                SCNVector3(-extent, 0, i), SCNVector3(extent, 0, i),
            ])
            if isMajor { majorVertices = target } else { minorVertices = target }
            i += minorStep
        }

        root.addChildNode(makeLineNode(vertices: minorVertices, color: UIColor.systemGray.withAlphaComponent(0.25)))
        root.addChildNode(makeLineNode(vertices: majorVertices, color: UIColor.systemGray.withAlphaComponent(0.55)))

        var tick = majorStep
        while tick <= extent {
            root.addChildNode(makeLabelNode("\(Int(tick))", at: SCNVector3(tick, 0.2, extent + 6)))
            tick += majorStep
        }
        root.addChildNode(makeLabelNode("mm", at: SCNVector3(-extent - 2, 0.2, extent + 6)))

        return root
    }

    private static func makeLineNode(vertices: [SCNVector3], color: UIColor) -> SCNNode {
        let source = SCNGeometrySource(vertices: vertices)
        let indices = [Int32](Int32(0)..<Int32(vertices.count))
        let element = SCNGeometryElement(indices: indices, primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        geometry.materials = [material]
        return SCNNode(geometry: geometry)
    }

    private static func makeLabelNode(_ text: String, at position: SCNVector3) -> SCNNode {
        let textGeometry = SCNText(string: text, extrusionDepth: 0)
        textGeometry.font = UIFont.systemFont(ofSize: 10, weight: .medium)
        textGeometry.flatness = 0.3
        let material = SCNMaterial()
        material.diffuse.contents = UIColor.secondaryLabel
        material.lightingModel = .constant
        textGeometry.materials = [material]

        let node = SCNNode(geometry: textGeometry)
        node.scale = SCNVector3(0.5, 0.5, 0.5)
        node.eulerAngles.x = -Float.pi / 2
        node.position = position
        return node
    }
}

private extension SCNVector3 {
    var simd: SIMD3<Float> { SIMD3(x, y, z) }
}
