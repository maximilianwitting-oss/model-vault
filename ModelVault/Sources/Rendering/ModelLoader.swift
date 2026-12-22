import Foundation
import SceneKit
import ModelIO
import SceneKit.ModelIO

enum ModelLoaderError: LocalizedError {
    case unsupportedFormat
    case emptyGeometry
    case parsingFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "Dateiformat wird nicht unterstützt."
        case .emptyGeometry: "Das Modell enthält keine Geometrie."
        case .parsingFailed(let reason): "Fehler beim Einlesen: \(reason)"
        }
    }
}

/// Dispatches to the right parsing strategy per format and returns a normalized SCNScene
/// ready for both thumbnail rendering and the interactive viewer.
enum ModelLoader {
    /// `normalized: false` keeps the file's native coordinates (e.g. true millimeters for STL/3MF)
    /// instead of rescaling into the ~2 unit viewer box — needed when the CAD editor loads an
    /// existing model as a base shape to combine with real-millimeter-scale primitives.
    static func loadScene(from url: URL, format: ModelFormat, normalized: Bool = true) throws -> SCNScene {
        let scene: SCNScene
        switch format {
        case .obj, .usdz, .ply:
            scene = try loadViaModelIO(url: url)
        case .stl:
            let geometry = try STLParser.parseGeometry(url: url)
            scene = SCNScene()
            scene.rootNode.addChildNode(zUpToYUp(SCNNode(geometry: geometry)))
        case .threeMF:
            let node = try ThreeMFParser.parseNode(url: url)
            scene = SCNScene()
            scene.rootNode.addChildNode(zUpToYUp(node))
        }
        if normalized {
            normalize(scene: scene)
        }
        // Every thread has its own implicit SceneKit transaction. Left open on this background
        // thread, it could land after the caller's changes and turn a painted model gray again.
        SCNTransaction.flush()
        return scene
    }

    /// STL/3MF are authored Z-up (build plate = XY), SceneKit is Y-up. Without this, printed
    /// parts showed up lying on their back in thumbnails, the viewer and the CAD editor.
    /// Every scene this loader returns is therefore Y-up, whatever the source format.
    private static func zUpToYUp(_ node: SCNNode) -> SCNNode {
        let container = SCNNode()
        container.eulerAngles.x = -.pi / 2
        container.addChildNode(node)
        return container
    }

    private static func loadViaModelIO(url: URL) throws -> SCNScene {
        let asset = MDLAsset(url: url)
        guard asset.count > 0 else { throw ModelLoaderError.emptyGeometry }
        let scene = SCNScene(mdlAsset: asset)
        guard !scene.rootNode.childNodes.isEmpty else { throw ModelLoaderError.emptyGeometry }
        return scene
    }

    /// Centers the model at the origin and scales it into a ~2 unit bounding box, since
    /// source files vary wildly in native units (millimeter-scale STL vs. meter-scale OBJ/USDZ).
    @discardableResult
    static func normalize(scene: SCNScene) -> Float? {
        let (boundsMin, boundsMax) = scene.rootNode.boundingBox
        let size = SCNVector3(
            boundsMax.x - boundsMin.x,
            boundsMax.y - boundsMin.y,
            boundsMax.z - boundsMin.z
        )
        let largest = max(size.x, max(size.y, size.z))
        guard largest > 0, largest.isFinite else { return nil }

        let scale = 2.0 / largest
        let center = SCNVector3(
            (boundsMin.x + boundsMax.x) / 2,
            (boundsMin.y + boundsMax.y) / 2,
            (boundsMin.z + boundsMax.z) / 2
        )

        let container = SCNNode()
        for child in scene.rootNode.childNodes {
            container.addChildNode(child)
        }
        container.scale = SCNVector3(scale, scale, scale)
        container.position = SCNVector3(-center.x * scale, -center.y * scale, -center.z * scale)
        // The pivot sits in the model's center. Rotating `container` itself would swing models
        // whose file origin is at a corner around that corner instead of spinning them in place.
        let pivot = SCNNode()
        pivot.addChildNode(container)
        scene.rootNode.addChildNode(pivot)
        return scale
    }
}
