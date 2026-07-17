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

    private static func makeLine(from a: SIMD3<Float>, to b: SIMD3<Float>, color: UIColor = color) -> SCNNode {
        let source = SCNGeometrySource(vertices: [SCNVector3(a), SCNVector3(b)])
        let element = SCNGeometryElement(indices: [Int32(0), Int32(1)], primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        geometry.materials = [material]
        return SCNNode(geometry: geometry)
    }

    private static func makeLabel(_ text: String, at position: SIMD3<Float>, color: UIColor = color) -> SCNNode {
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

    // MARK: Design ruler (TinkerCAD's "Ruler" / Maßband)

    private static let rulerColor = UIColor.systemRed

    /// Dimension lines for the WHOLE design along the axes: the union bounding box's width,
    /// depth, and height, each as a tick-ended measure line with a mm label, laid out just
    /// outside the design on the workplane. When a shape is selected, two fainter lines show
    /// its distance from the origin in X and Z — TinkerCAD's ruler readout.
    static func makeDesignRulerNode(
        unionMin: SIMD3<Float>,
        unionMax: SIMD3<Float>,
        selectedMin: SIMD3<Float>?
    ) -> SCNNode {
        let root = SCNNode()
        root.name = "designRuler"
        let y: Float = 0.3
        let zLine = unionMax.z + 8
        let xLine = unionMax.x + 8

        func measure(_ text: String, from a: SIMD3<Float>, to b: SIMD3<Float>, tick: SIMD3<Float>, labelOffset: SIMD3<Float>, color: UIColor) {
            root.addChildNode(makeLine(from: a, to: b, color: color))
            root.addChildNode(makeLine(from: a - tick, to: a + tick, color: color))
            root.addChildNode(makeLine(from: b - tick, to: b + tick, color: color))
            root.addChildNode(makeLabel(text, at: (a + b) / 2 + labelOffset, color: color))
        }

        // Width (X), in front of the design.
        measure(
            rulerFormatted(unionMax.x - unionMin.x),
            from: SIMD3(unionMin.x, y, zLine), to: SIMD3(unionMax.x, y, zLine),
            tick: SIMD3(0, 0, 2), labelOffset: SIMD3(0, 2.5, 4), color: rulerColor
        )
        // Depth (Z), to the design's right.
        measure(
            rulerFormatted(unionMax.z - unionMin.z),
            from: SIMD3(xLine, y, unionMin.z), to: SIMD3(xLine, y, unionMax.z),
            tick: SIMD3(2, 0, 0), labelOffset: SIMD3(4, 2.5, 0), color: rulerColor
        )
        // Height (Y), standing at the front-right corner.
        measure(
            rulerFormatted(unionMax.y - unionMin.y),
            from: SIMD3(xLine, min(unionMin.y, 0), zLine), to: SIMD3(xLine, unionMax.y, zLine),
            tick: SIMD3(1.4, 0, 1.4), labelOffset: SIMD3(3, 0, 3), color: rulerColor
        )

        // Selected shape's offset from the origin (only meaningful when it's off-origin).
        if let selectedMin {
            let faint = rulerColor.withAlphaComponent(0.55)
            if abs(selectedMin.x) > 0.05 {
                measure(
                    rulerFormatted(abs(selectedMin.x)),
                    from: SIMD3(0, y, zLine + 6), to: SIMD3(selectedMin.x, y, zLine + 6),
                    tick: SIMD3(0, 0, 1.4), labelOffset: SIMD3(0, 2.5, 4), color: faint
                )
            }
            if abs(selectedMin.z) > 0.05 {
                measure(
                    rulerFormatted(abs(selectedMin.z)),
                    from: SIMD3(xLine + 6, y, 0), to: SIMD3(xLine + 6, y, selectedMin.z),
                    tick: SIMD3(1.4, 0, 0), labelOffset: SIMD3(4, 2.5, 0), color: faint
                )
            }
        }
        return root
    }

    private static func rulerFormatted(_ mm: Float) -> String {
        String(format: "%.1f mm", mm)
    }
}
