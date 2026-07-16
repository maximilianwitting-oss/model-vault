import Foundation
import SceneKit
import UIKit
import Metal

/// Renders a normalized SCNScene into a still image entirely offscreen (no on-screen SCNView
/// needed), used both for gallery thumbnails and as a fallback preview while a model loads.
enum ThumbnailRenderer {
    static let renderSize = CGSize(width: 512, height: 512)

    static func render(scene: SCNScene) -> UIImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }

        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 40
        camera.zNear = 0.01
        camera.zFar = 100
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(2.2, 1.8, 2.4)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cameraNode)

        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 1100
        keyLight.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 4, 0)
        scene.rootNode.addChildNode(keyLight)

        let ambientLight = SCNNode()
        ambientLight.light = SCNLight()
        ambientLight.light?.type = .ambient
        ambientLight.light?.intensity = 450
        ambientLight.light?.color = UIColor.white
        scene.rootNode.addChildNode(ambientLight)

        scene.background.contents = UIColor.clear

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        renderer.autoenablesDefaultLighting = false

        return renderer.snapshot(atTime: 0, with: renderSize, antialiasingMode: .multisampling4X)
    }
}
