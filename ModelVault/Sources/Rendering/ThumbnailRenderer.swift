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
        // Frame the whole bounding sphere: compact shapes like cubes used to be clipped at the
        // corners because the fixed camera only fit the ~2 unit largest side, not the diagonal.
        let (center, radius) = scene.rootNode.boundingSphere
        let direction = simd_normalize(SIMD3<Float>(2.2, 1.8, 2.4))
        let distance = max(Float(radius), 0.1) / sin(Float(camera.fieldOfView) / 2 * .pi / 180) * 1.04
        let target = SIMD3<Float>(Float(center.x), Float(center.y), Float(center.z))
        cameraNode.simdPosition = target + direction * distance
        cameraNode.simdLook(at: target)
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
