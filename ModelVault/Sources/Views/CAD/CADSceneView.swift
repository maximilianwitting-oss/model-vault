import SwiftUI
import SceneKit
import simd

enum CADCameraCommand: Equatable {
    case reset, zoomIn, zoomOut
    /// TinkerCAD ViewCube-style standard views plus fit-to-scene.
    case top, front, side, fit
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
        /// What each shape node's geometry was last built from — compared every `syncNodes` so
        /// mesh-changing edits (polygon side count, text content, grouping) rebuild the preview
        /// geometry instead of showing a stale mesh forever.
        private var meshSignatures: [UUID: String] = [:]
        private var shapesRoot = SCNNode()
        private var dimensionNode: SCNNode?
        /// What `dimensionNode` was built for (shape + its size) — while it matches, moves and
        /// rotations only update the node transform. Rebuilding the SCNText labels every drag
        /// frame costs allocation and glyph rasterization and makes dragging stutter.
        private var dimensionSignature: String?
        private var liftHandleNode: SCNNode?
        private var scaleHandleNodes: [SCNNode] = []
        /// Which shape the current handle nodes belong to — handles are rebuilt on selection
        /// change and merely repositioned otherwise.
        private var handlesShapeID: UUID?
        private var designRulerNode: SCNNode?
        private var designRulerSignature: String?

        private static let defaultYaw: Float = -.pi / 4
        private static let defaultPitch: Float = -0.5
        private static let defaultDistance: Float = 260
        private static let liftHandleName = "liftHandle"
        private static let scaleHandleCornerPrefix = "scaleHandle.corner."
        private static let scaleHandleTopName = "scaleHandle.top"

        private var yaw: Float = Coordinator.defaultYaw
        private var pitch: Float = Coordinator.defaultPitch
        private var distance: Float = Coordinator.defaultDistance
        /// Point the camera rig orbits around — stays at the origin except after `.fit`, which
        /// recenters on the design so "Alles einpassen" works even for off-center models.
        private var cameraTarget = SIMD3<Float>(0, 0, 0)

        private var dragShapeID: UUID?
        private var liftShapeID: UUID?
        private var liftStartY: Float?
        private var pinchShapeID: UUID?
        private var pinchStartScale: SIMD3<Float>?
        private var rotateStartAngle: Float?
        /// Active corner/top scale-handle drag (TinkerCAD's white resize grips). The start
        /// bounding box and scale are frozen at `.began` so the whole drag maps finger →
        /// dimensions against one fixed anchor instead of compounding frame-to-frame.
        private var scaleShapeID: UUID?
        private var scaleCornerIndex: Int?
        private var scaleIsHeight = false
        private var scaleStartScale: SIMD3<Float>?
        private var scaleStartMin = SIMD3<Float>(0, 0, 0)
        private var scaleStartMax = SIMD3<Float>(0, 0, 0)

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
                cameraTarget = .zero
            case .zoomIn:
                distance = max(60, distance * 0.75)
            case .zoomOut:
                distance = min(1500, distance * 1.3)
            case .top:
                // Just shy of -π/2: with (pitch, yaw, 0) euler order, exactly overhead makes
                // yaw and roll degenerate (gimbal lock) and orbit-dragging out of it jumps.
                pitch = -1.45
            case .front:
                pitch = 0
                yaw = 0
            case .side:
                pitch = 0
                yaw = .pi / 2
            case .fit:
                fitToScene()
            }
            updateCameraTransform()
        }

        /// Frames the whole design: recenters the orbit target on the union bounding box and
        /// backs the camera off far enough for the bounding sphere to fit the 45° field of view.
        private func fitToScene() {
            let boxes = document.visibleShapes.map { $0.worldBoundingBox() }
            guard !boxes.isEmpty else {
                cameraTarget = .zero
                distance = Coordinator.defaultDistance
                return
            }
            var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            for box in boxes {
                minPoint = simd_min(minPoint, box.min)
                maxPoint = simd_max(maxPoint, box.max)
            }
            cameraTarget = (minPoint + maxPoint) / 2
            var radius = max(simd_length(maxPoint - minPoint) / 2, 10)
            // The design ruler draws its measure lines and labels up to ~15mm outside the
            // union box — include that so "fit" doesn't crop the dimensions off-screen.
            if document.showDesignRuler { radius += 15 }
            // The camera's 45° is vertical; in portrait the horizontal field is far narrower,
            // so fit against whichever is smaller or wide designs get cut off at the sides.
            let verticalHalf: Float = 22.5 * .pi / 180
            let bounds = scnView?.bounds.size ?? CGSize(width: 1, height: 1)
            let aspect = Float(bounds.width / max(bounds.height, 1))
            let halfFOV = aspect < 1 ? atan(tan(verticalHalf) * aspect) : verticalHalf
            // Generous margin (and a higher floor than free zoom allows): the selection's lift
            // cone and scale grips sit outside the shapes' bounding box, and a tight fit blows
            // them up to screen-filling size for small designs.
            distance = min(1500, max(110, radius / sin(halfFOV) * 1.15))
        }

        /// Rebuilds shape nodes to match `document.shapes` (cheap per-shape preview, not a
        /// boolean merge) and refreshes the selection highlight, materials, and lift handle.
        func syncNodes() {
            let currentIDs = Set(document.shapes.map(\.id))
            for (id, node) in shapeNodesByID where !currentIDs.contains(id) {
                node.removeFromParentNode()
                shapeNodesByID.removeValue(forKey: id)
                meshSignatures.removeValue(forKey: id)
            }
            for shape in document.shapes {
                let node: SCNNode
                let signature = Coordinator.meshSignature(for: shape)
                if let existing = shapeNodesByID[shape.id] {
                    node = existing
                    if meshSignatures[shape.id] != signature {
                        node.geometry = shape.localPolygons.toSCNGeometry(color: shape.color)
                        meshSignatures[shape.id] = signature
                    }
                } else {
                    node = shape.makePreviewNode()
                    shapesRoot.addChildNode(node)
                    shapeNodesByID[shape.id] = node
                    meshSignatures[shape.id] = signature
                }
                node.simdPosition = shape.position
                node.simdOrientation = shape.orientation
                node.simdScale = shape.scale
                node.isHidden = shape.isHidden
                switch document.shading {
                case .solid: node.opacity = shape.role == .hole ? 0.45 : 1.0
                case .xray: node.opacity = shape.role == .hole ? 0.25 : 0.4
                case .wireframe: node.opacity = 1
                }
                let isMultiSelected = document.multiSelectedIDs.contains(shape.id)
                let isSelected = shape.id == document.selectedShapeID
                // SceneKit IGNORES the alpha channel of emission colors — an alpha-faded white
                // acts as FULL white emission and washes every selected shape out to pure white
                // (verified by pixel-sampling a render). Encode the intensity in the color
                // value itself, and keep it subtle: the grips and dimension overlay already
                // mark the selection clearly.
                let highlight: UIColor = isMultiSelected
                    ? UIColor(red: 0.45, green: 0.26, blue: 0.0, alpha: 1)
                    : (isSelected ? UIColor(white: 0.12, alpha: 1) : UIColor.black)
                let material = node.geometry?.firstMaterial
                material?.emission.contents = highlight
                // Diffuse is reasserted every sync (not just at node creation) so palette color
                // changes show immediately, and holes render TinkerCAD-gray regardless of the
                // color they had while solid.
                material?.diffuse.contents = shape.role == .hole ? UIColor.systemGray2 : shape.color
                material?.fillMode = document.shading == .wireframe ? .lines : .fill
                // X-ray: every surface visible through the others, like Blender's Alt+Z.
                material?.writesToDepthBuffer = document.shading != .xray
            }

            syncCameraProjection()
            syncSelectionDecorations()
            syncDesignRuler()
        }

        /// Selection dimension overlay + manipulation handles. Rebuilt only when the selection
        /// or its size changes; pure moves/rotations just update transforms and positions.
        private func syncSelectionDecorations() {
            guard let selectedID = document.selectedShapeID,
                  let shape = document.shapes.first(where: { $0.id == selectedID }) else {
                dimensionNode?.removeFromParentNode()
                dimensionNode = nil
                dimensionSignature = nil
                removeHandles()
                return
            }

            let size = shape.worldSize
            let signature = "\(shape.id)|\(Int(size.x * 100))|\(Int(size.y * 100))|\(Int(size.z * 100))"
            if signature != dimensionSignature {
                dimensionNode?.removeFromParentNode()
                let overlay = CADDimensionOverlay.makeNode(for: shape)
                shapesRoot.addChildNode(overlay)
                dimensionNode = overlay
                dimensionSignature = signature
            } else {
                dimensionNode?.simdPosition = shape.position
                dimensionNode?.simdOrientation = shape.orientation
            }

            guard !shape.isLocked, !shape.isHidden else {
                removeHandles()
                return
            }

            if handlesShapeID != shape.id {
                removeHandles()
                // TinkerCAD's cone handle above the selection — dragging it moves the shape
                // vertically, the one translation the ground-plane drag can't do. Offset well
                // above the top scale handle so the two grab targets don't overlap.
                let handle = Coordinator.makeLiftHandle()
                shapesRoot.addChildNode(handle)
                liftHandleNode = handle
                // TinkerCAD's white resize grips: one cube per bottom corner of the bounding
                // box plus one on the top face center. Corner order matches
                // `anchorSide(forCorner:)` — don't reorder one without the other.
                for index in 0..<4 {
                    let grip = Coordinator.makeScaleHandle(name: Coordinator.scaleHandleCornerPrefix + "\(index)")
                    shapesRoot.addChildNode(grip)
                    scaleHandleNodes.append(grip)
                }
                let topGrip = Coordinator.makeScaleHandle(name: Coordinator.scaleHandleTopName)
                shapesRoot.addChildNode(topGrip)
                scaleHandleNodes.append(topGrip)
                handlesShapeID = shape.id
            }

            let box = shape.worldBoundingBox()
            liftHandleNode?.position = SCNVector3(shape.position.x, box.max.y + 10, shape.position.z)
            let corners: [(Float, Float)] = [
                (box.min.x, box.min.z), (box.max.x, box.min.z),
                (box.max.x, box.max.z), (box.min.x, box.max.z),
            ]
            for (index, corner) in corners.enumerated() where index < scaleHandleNodes.count {
                scaleHandleNodes[index].position = SCNVector3(corner.0, box.min.y + 1.8, corner.1)
            }
            if scaleHandleNodes.count > 4 {
                scaleHandleNodes[4].position = SCNVector3(shape.position.x, box.max.y + 2, shape.position.z)
            }
        }

        private func removeHandles() {
            liftHandleNode?.removeFromParentNode()
            liftHandleNode = nil
            scaleHandleNodes.forEach { $0.removeFromParentNode() }
            scaleHandleNodes.removeAll()
            handlesShapeID = nil
        }

        /// The whole-design ruler (TinkerCAD's Maßband): rebuilt only when its inputs — the
        /// union bounding box or the selected shape's origin offset — actually change.
        private func syncDesignRuler() {
            guard document.showDesignRuler, !document.visibleShapes.isEmpty else {
                designRulerNode?.removeFromParentNode()
                designRulerNode = nil
                designRulerSignature = nil
                return
            }
            var unionMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var unionMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            for shape in document.visibleShapes {
                let box = shape.worldBoundingBox()
                unionMin = simd_min(unionMin, box.min)
                unionMax = simd_max(unionMax, box.max)
            }
            let selectedMin = document.selectedShapeID
                .flatMap { id in document.shapes.first { $0.id == id } }
                .map { $0.worldBoundingBox().min }

            func rounded(_ v: SIMD3<Float>) -> String { "\(Int(v.x * 10)),\(Int(v.y * 10)),\(Int(v.z * 10))" }
            let signature = rounded(unionMin) + "|" + rounded(unionMax) + "|" + (selectedMin.map(rounded) ?? "-")
            guard signature != designRulerSignature else { return }

            designRulerNode?.removeFromParentNode()
            let ruler = CADDimensionOverlay.makeDesignRulerNode(
                unionMin: unionMin,
                unionMax: unionMax,
                selectedMin: selectedMin
            )
            shapesRoot.addChildNode(ruler)
            designRulerNode = ruler
            designRulerSignature = signature
        }

        private static func meshSignature(for shape: CADShape) -> String {
            "\(shape.kind.rawValue)|\(shape.sides ?? -1)|\(shape.cornerRadius ?? -1)|\(shape.textContent ?? "")|\(shape.importedPolygons?.count ?? -1)"
        }

        private static func makeLiftHandle() -> SCNNode {
            let cone = SCNCone(topRadius: 0, bottomRadius: 2.4, height: 5)
            let material = SCNMaterial()
            material.diffuse.contents = UIColor.systemOrange
            material.lightingModel = .constant
            cone.materials = [material]
            let node = SCNNode(geometry: cone)
            node.name = Coordinator.liftHandleName
            return node
        }

        private static func makeScaleHandle(name: String) -> SCNNode {
            // TinkerCAD-style white grip with a dark outline, via the inverted-hull trick: a
            // slightly larger dark cube whose FRONT faces are culled renders only where it
            // wraps around the white cube's silhouette, producing a border that keeps the grip
            // visible against the light grid and against white shapes alike. Both nodes carry
            // the handle name — a hit can land on either.
            let face = SCNBox(width: 3.6, height: 3.6, length: 3.6, chamferRadius: 0.5)
            let faceMaterial = SCNMaterial()
            faceMaterial.diffuse.contents = UIColor.white
            faceMaterial.lightingModel = .constant
            face.materials = [faceMaterial]
            let node = SCNNode(geometry: face)
            node.name = name

            let outline = SCNBox(width: 3.6, height: 3.6, length: 3.6, chamferRadius: 0.5)
            let outlineMaterial = SCNMaterial()
            outlineMaterial.diffuse.contents = UIColor(white: 0.25, alpha: 1)
            outlineMaterial.lightingModel = .constant
            outlineMaterial.cullMode = .front
            outline.materials = [outlineMaterial]
            let outlineNode = SCNNode(geometry: outline)
            outlineNode.name = name
            outlineNode.scale = SCNVector3(1.25, 1.25, 1.25)
            node.addChildNode(outlineNode)
            return node
        }

        /// Which side of the anchor each corner lies on, per axis (see the corner order in
        /// `syncNodes`) — the drag keeps the shape on its original side so it can't flip
        /// through the anchor corner.
        private static func anchorSide(forCorner index: Int) -> (x: Float, z: Float) {
            switch index {
            case 0: (-1, -1)
            case 1: (1, -1)
            case 2: (1, 1)
            default: (-1, 1)
            }
        }

        @objc func handleTap(_ gr: UITapGestureRecognizer) {
            guard let scnView else { return }
            let point = gr.location(in: scnView)
            let hits = scnView.hitTest(point, options: nil)
            // Tapping a manipulation handle shouldn't clear the selection it belongs to.
            if let name = hits.first?.node.name,
               name == Coordinator.liftHandleName || name.hasPrefix("scaleHandle") { return }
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
                let hitName = hits.first?.node.name
                if hitName == Coordinator.liftHandleName,
                   let id = document.selectedShapeID, let shape = shape(for: id) {
                    guard !shape.isLocked else { return }
                    liftShapeID = id
                    liftStartY = shape.position.y
                    dragShapeID = nil
                    document.pushUndo("Angehoben", systemImage: "arrow.up.and.down")
                } else if let hitName,
                          hitName.hasPrefix(Coordinator.scaleHandleCornerPrefix) || hitName == Coordinator.scaleHandleTopName,
                          let id = document.selectedShapeID, let shape = shape(for: id), !shape.isLocked {
                    scaleShapeID = id
                    scaleIsHeight = hitName == Coordinator.scaleHandleTopName
                    scaleCornerIndex = scaleIsHeight ? nil : Int(hitName.dropFirst(Coordinator.scaleHandleCornerPrefix.count))
                    scaleStartScale = shape.scale
                    let box = shape.worldBoundingBox()
                    scaleStartMin = box.min
                    scaleStartMax = box.max
                    dragShapeID = nil
                    document.pushUndo("Größe geändert", systemImage: "arrow.up.left.and.arrow.down.right")
                } else {
                    let hitID = hits.first.flatMap { UUID(uuidString: $0.node.name ?? "") }
                    let isMovable = hitID.flatMap { shape(for: $0) }.map { !$0.isLocked } ?? false
                    dragShapeID = (hitID == document.selectedShapeID && isMovable) ? hitID : nil
                    if dragShapeID != nil { document.pushUndo("Verschoben", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
                }
            case .changed:
                if let id = scaleShapeID, let startScale = scaleStartScale {
                    if scaleIsHeight {
                        // Top grip: screen-vertical drag resizes height, bottom face anchored.
                        let translation = gr.translation(in: scnView)
                        let worldPerPoint = 2 * distance * tan(22.5 * .pi / 180) / Float(scnView.bounds.height)
                        let startHeight = max(scaleStartMax.y - scaleStartMin.y, 1e-4)
                        let dragged = startHeight - Float(translation.y) * worldPerPoint
                        let newHeight = max(0.5, CADDocument.snapped(dragged, to: document.snapStep))
                        update(id) {
                            $0.scale.y = startScale.y * (newHeight / startHeight)
                            $0.position.y = scaleStartMin.y + newHeight / 2
                        }
                    } else if let cornerIndex = scaleCornerIndex,
                              let world = groundPoint(for: point, in: scnView, planeY: scaleStartMin.y) {
                        // Corner grip: the dragged corner follows the finger on the ground
                        // plane; the diagonally opposite corner stays fixed. Extents are
                        // measured on the world bounding box, so for a rotated shape the grip
                        // tracks the box (not the finger exactly) — same as the dimension
                        // fields, which also edit local-axis sizes.
                        let side = Coordinator.anchorSide(forCorner: cornerIndex)
                        let anchorX = side.x > 0 ? scaleStartMin.x : scaleStartMax.x
                        let anchorZ = side.z > 0 ? scaleStartMin.z : scaleStartMax.z
                        let startExtentX = max(scaleStartMax.x - scaleStartMin.x, 1e-4)
                        let startExtentZ = max(scaleStartMax.z - scaleStartMin.z, 1e-4)
                        let newExtentX = max(0.5, CADDocument.snapped(abs(world.x - anchorX), to: document.snapStep))
                        let newExtentZ = max(0.5, CADDocument.snapped(abs(world.z - anchorZ), to: document.snapStep))
                        update(id) {
                            $0.scale.x = startScale.x * (newExtentX / startExtentX)
                            $0.scale.z = startScale.z * (newExtentZ / startExtentZ)
                            $0.position.x = anchorX + side.x * newExtentX / 2
                            $0.position.z = anchorZ + side.z * newExtentZ / 2
                        }
                    }
                } else if let id = liftShapeID, let startY = liftStartY {
                    // Screen-vertical drag → world-Y move. The scale factor is the world height
                    // one screen point covers at the orbit distance (45° FOV) — an approximation
                    // that ignores camera pitch, but tracks the finger closely at typical angles.
                    let translation = gr.translation(in: scnView)
                    let worldPerPoint = 2 * distance * tan(22.5 * .pi / 180) / Float(scnView.bounds.height)
                    let newY = CADDocument.snapped(startY - Float(translation.y) * worldPerPoint, to: document.snapStep)
                    update(id) { $0.position.y = newY }
                } else if let id = dragShapeID, let shape = shape(for: id) {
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
                liftShapeID = nil
                liftStartY = nil
                scaleShapeID = nil
                scaleCornerIndex = nil
                scaleIsHeight = false
                scaleStartScale = nil
            }
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            guard let scnView else { return }
            switch gr.state {
            case .began:
                let point = gr.location(in: scnView)
                let hits = scnView.hitTest(point, options: nil)
                let hitID = hits.first.flatMap { UUID(uuidString: $0.node.name ?? "") }
                if hitID == document.selectedShapeID, let id = hitID, let shape = shape(for: id), !shape.isLocked {
                    pinchShapeID = id
                    pinchStartScale = shape.scale
                    document.pushUndo("Größe geändert", systemImage: "arrow.up.left.and.arrow.down.right")
                } else {
                    pinchShapeID = nil
                }
            case .changed:
                if let id = pinchShapeID, let start = pinchStartScale {
                    let factor = Float(gr.scale)
                    update(id) { $0.scale = start * max(0.05, factor) }
                } else {
                    distance = max(60, min(1500, distance / Float(gr.scale)))
                    gr.scale = 1
                    updateCameraTransform()
                }
            default:
                pinchShapeID = nil
                pinchStartScale = nil
            }
        }

        @objc func handleRotation(_ gr: UIRotationGestureRecognizer) {
            guard let id = document.selectedShapeID, shape(for: id)?.isLocked == false else { return }
            switch gr.state {
            case .began:
                rotateStartAngle = shape(for: id)?.rotationY
                document.pushUndo("Gedreht", systemImage: "rotate.right")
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

        private func syncCameraProjection() {
            guard let camera = cameraNode?.camera, camera.usesOrthographicProjection != document.isOrthographic else { return }
            camera.usesOrthographicProjection = document.isOrthographic
            updateCameraTransform()
        }

        private var cameraNode: SCNNode? {
            scnView?.scene?.rootNode.childNode(withName: "cameraRig", recursively: false)?
                .childNode(withName: "camera", recursively: false)
        }

        private func updateCameraTransform() {
            guard let rig = scnView?.scene?.rootNode.childNode(withName: "cameraRig", recursively: false) else { return }
            rig.position = SCNVector3(cameraTarget)
            rig.eulerAngles = SCNVector3(pitch, yaw, 0)
            rig.childNode(withName: "camera", recursively: false)?.position = SCNVector3(0, 0, distance)
            // Matches the perspective view's visible height at the orbit target, so switching
            // projection keeps the design the same size on screen and handle drags stay calibrated.
            cameraNode?.camera?.orthographicScale = Double(distance * tan(22.5 * .pi / 180))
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
