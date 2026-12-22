import SwiftUI
import SceneKit
import UIKit
import simd

/// A request to fly the camera to a fixed viewpoint. Each request has its own ID, so picking the
/// same view again after orbiting works too.
struct CameraMove: Equatable {
    let id = UUID()
    let transform: simd_float4x4
    let animated: Bool
}

/// Keeps SceneKit's orbit controls and adds a surface tap only while the measuring tool is active.
struct InteractiveModelScene: UIViewRepresentable {
    let scene: SCNScene
    let camera: SCNNode
    var move: CameraMove?
    let measurementRoot: SCNNode?
    let onSurfaceTap: (SIMD3<Float>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = scene
        view.backgroundColor = .clear
        view.isOpaque = false
        view.pointOfView = camera
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        // Always orbit the model's center; SceneKit's automatic target drifts with the drag.
        view.defaultCameraController.automaticTarget = false
        view.defaultCameraController.target = SCNVector3Zero
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.antialiasingMode = .multisampling4X
        view.accessibilityIdentifier = "interactiveModelScene"

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tap.isEnabled = false
        view.addGestureRecognizer(tap)
        context.coordinator.recognizer = tap
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        if view.scene !== scene {
            view.scene = scene
            view.pointOfView = camera
        }
        if let move, context.coordinator.lastMove != move.id {
            context.coordinator.lastMove = move.id
            fly(view, to: move)
        }
        context.coordinator.measurementRoot = measurementRoot
        context.coordinator.onSurfaceTap = onSurfaceTap
        context.coordinator.recognizer?.isEnabled = measurementRoot != nil
    }

    private func fly(_ view: SCNView, to move: CameraMove) {
        view.defaultCameraController.stopInertia()
        // Orbiting may have left the view on a camera of SceneKit's own; continue from there.
        if let current = view.pointOfView {
            camera.simdTransform = current.presentation.simdWorldTransform
        }
        view.pointOfView = camera
        view.defaultCameraController.target = SCNVector3Zero
        SCNTransaction.begin()
        SCNTransaction.animationDuration = move.animated ? 0.6 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.1, 1)
        camera.simdTransform = move.transform
        SCNTransaction.commit()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var lastMove: UUID?
        var recognizer: UITapGestureRecognizer?
        var measurementRoot: SCNNode?
        var onSurfaceTap: ((SIMD3<Float>) -> Void)?

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? SCNView, let measurementRoot else { return }
            let options: [SCNHitTestOption: Any] = [
                .rootNode: measurementRoot,
                .searchMode: SCNHitTestSearchMode.closest.rawValue
            ]
            guard let hit = view.hitTest(recognizer.location(in: view), options: options).first else { return }
            let point = hit.worldCoordinates
            onSurfaceTap?(SIMD3(point.x, point.y, point.z))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
