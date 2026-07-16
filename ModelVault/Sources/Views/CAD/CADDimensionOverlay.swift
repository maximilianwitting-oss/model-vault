import SceneKit
import UIKit
import simd

/// Draws a small ruler — three edge lines plus billboarded mm labels — around the currently
/// selected shape's bounding box, mirroring TinkerCAD's on-canvas dimension indicators.
enum CADDimensionOverlay {
    private static let color = UIColor.systemYellow
    private static let margin: Float = 5

    static func makeNode(for shape: CADShape) -> SCNNode {
        let size = shape.worldSize
        let half = size / 2
        let origin = SIMD3<Float>(-half.x - margin, -half.y - margin, -half.z - margin)

        let root = SCNNode()
        root.name = "dimensionOverlay"

        root.addChildNode(makeLine(from: origin, to: origin + SIMD3(size.x, 0, 0)))
        root.addChildNode(makeLine(from: origin, to: origin + SIMD3(0, size.y, 0)))
        root.addChildNode(makeLine(from: origin, to: origin + SIMD3(0, 0, size.z)))

        root.addChildNode(makeLabel(formatted(size.x), at: origin + SIMD3(size.x / 2, 0, 0)))
        root.addChildNode(makeLabel(formatted(size.y), at: origin + SIMD3(0, size.y / 2, 0)))
        root.addChildNode(makeLabel(formatted(size.z), at: origin + SIMD3(0, 0, size.z / 2)))

        root.simdPosition = shape.position
        root.simdOrientation = shape.orientation
        return root
    }

    private static func formatted(_ mm: Float) -> String {
        String(format: "%.0f mm", mm)
    }

    private static func makeLine(from a: SIMD3<Float>, to b: SIMD3<Float>) -> SCNNode {
        let source = SCNGeometrySource(vertices: [SCNVector3(a), SCNVector3(b)])
        let element = SCNGeometryElement(indices: [Int32(0), Int32(1)], primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        geometry.materials = [material]
        return SCNNode(geometry: geometry)
    }

    private static func makeLabel(_ text: String, at position: SIMD3<Float>) -> SCNNode {
        let textGeometry = SCNText(string: text, extrusionDepth: 0)
        textGeometry.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        textGeometry.flatness = 0.3
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        textGeometry.materials = [material]

        let textNode = SCNNode(geometry: textGeometry)
        textNode.scale = SCNVector3(0.5, 0.5, 0.5)
        // Center the text horizontally rather than growing from its origin corner.
        let (minBound, maxBound) = textNode.boundingBox
        textNode.pivot = SCNMatrix4MakeTranslation((minBound.x + maxBound.x) / 2, (minBound.y + maxBound.y) / 2, 0)

        let anchor = SCNNode()
        anchor.addChildNode(textNode)
        anchor.position = SCNVector3(position)
        anchor.constraints = [SCNBillboardConstraint()]
        return anchor
    }
}
