import SceneKit
import UIKit

/// The light rig and paint shared by thumbnails, viewer and shared images, so a model looks the
/// same on its card as in the opened view.
enum StudioLighting {
    static let nodeName = "mvStudioLight"

    static func install(in scene: SCNScene) {
        func light(_ type: SCNLight.LightType, intensity: CGFloat, color: UIColor = .white, from position: SCNVector3? = nil) {
            let node = SCNNode()
            node.name = nodeName
            let light = SCNLight()
            light.type = type
            light.intensity = intensity
            light.color = color
            node.light = light
            if let position {
                node.position = position
                node.look(at: SCNVector3Zero)
            }
            scene.rootNode.addChildNode(node)
        }
        light(.directional, intensity: 780, color: UIColor(red: 1, green: 0.98, blue: 0.94, alpha: 1), from: SCNVector3(2.6, 5, 3.4))
        light(.directional, intensity: 260, color: UIColor(red: 0.86, green: 0.92, blue: 1, alpha: 1), from: SCNVector3(-4, 1.5, 2.5))
        light(.directional, intensity: 200, from: SCNVector3(-1, 2, -4))
        light(.ambient, intensity: 380)
    }
}

enum ModelPainter {
    /// What each material looked like in the file. Kept beside the material, because SceneKit
    /// treats values stored on it as shader arguments.
    private static let originals = NSMapTable<SCNMaterial, AnyObject>.weakToStrongObjects()
    private static let lock = NSLock()

    private static func original(of material: SCNMaterial) -> AnyObject {
        lock.lock()
        defer { lock.unlock() }
        if let known = originals.object(forKey: material) { return known }
        let contents = (material.diffuse.contents ?? UIColor.white) as AnyObject
        originals.setObject(contents, forKey: material)
        return contents
    }

    static func apply(_ paint: ModelPaint, format: ModelFormat, to root: SCNNode) {
        let color = paint.uiColor
        // USDZ files (own designs among them) only take the library color if nothing in them is colored.
        let isPlainUSD = format == .usdz && !hasOwnColors(root)
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                let original = original(of: material)
                let recolor = color != nil && (paint.isExplicit || isPlainUSD || usesLibraryDefault(format, geometry: geometry, original: original))
                material.diffuse.contents = recolor ? color : original
            }
        }
    }

    /// STL, 3MF and OBJ without colors come in as plain gray or white.
    private static func usesLibraryDefault(_ format: ModelFormat, geometry: SCNGeometry, original: Any?) -> Bool {
        guard [.stl, .threeMF, .obj].contains(format), geometry.sources(for: .color).isEmpty else { return false }
        guard let color = original as? UIColor else { return format != .obj }
        return isNeutral(color)
    }

    private static func isNeutral(_ color: UIColor) -> Bool {
        var saturation: CGFloat = 0
        return color.getHue(nil, saturation: &saturation, brightness: nil, alpha: nil) && saturation < 0.05
    }

    private static func hasOwnColors(_ root: SCNNode) -> Bool {
        var found = false
        root.enumerateHierarchy { node, stop in
            guard let geometry = node.geometry else { return }
            let isPlain = geometry.sources(for: .color).isEmpty && geometry.materials.allSatisfy { material in
                switch original(of: material) {
                case is NSNumber: true
                case let color as UIColor: isNeutral(color)
                case let value where CFGetTypeID(value) == CGColor.typeID:
                    isNeutral(UIColor(cgColor: value as! CGColor))
                default: false // textures
                }
            }
            if !isPlain {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}
