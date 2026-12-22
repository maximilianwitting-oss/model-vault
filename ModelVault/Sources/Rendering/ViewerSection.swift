import Foundation
import SceneKit

@MainActor
final class ViewerSection {
    enum Axis: String, CaseIterable {
        case width = "Breite"
        case depth = "Tiefe"
        case height = "Höhe"

        var index: Int {
            switch self {
            case .width: 0
            case .depth: 2
            case .height: 1
            }
        }
    }

    private struct MaterialState {
        let material: SCNMaterial
        let modifiers: [SCNShaderModifierEntryPoint: String]?
        let doubleSided: Bool
    }

    private var materials: [MaterialState] = []

    func install(on root: SCNNode, axis: Axis, position: Float, flipped: Bool) {
        restore()
        var seen: Set<ObjectIdentifier> = []
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials where seen.insert(ObjectIdentifier(material)).inserted {
                materials.append(MaterialState(material: material, modifiers: material.shaderModifiers,
                                               doubleSided: material.isDoubleSided))
            }
        }

        update(axis: axis, position: position, flipped: flipped)
        for state in materials {
            state.material.isDoubleSided = true
            state.material.shaderModifiers = [
                .geometry: Self.geometryModifier,
                .fragment: Self.fragmentModifier
            ]
        }
    }

    func update(axis: Axis, position: Float, flipped: Bool) {
        for state in materials {
            state.material.setValue(NSNumber(value: axis.index), forKey: "mvCutAxis")
            state.material.setValue(NSNumber(value: position), forKey: "mvCutPosition")
            state.material.setValue(NSNumber(value: flipped ? -1.0 : 1.0), forKey: "mvCutDirection")
        }
    }

    func restore() {
        for state in materials {
            state.material.shaderModifiers = state.modifiers
            state.material.isDoubleSided = state.doubleSided
            state.material.setValue(nil, forKey: "mvCutAxis")
            state.material.setValue(nil, forKey: "mvCutPosition")
            state.material.setValue(nil, forKey: "mvCutDirection")
        }
        materials.removeAll()
    }

    private static let geometryModifier = """
        #pragma varyings
        float3 mvSectionPosition;
        #pragma body
        out.mvSectionPosition = (scn_node.modelTransform * _geometry.position).xyz;
        """

    private static let fragmentModifier = """
        #pragma arguments
        int mvCutAxis;
        float mvCutPosition;
        float mvCutDirection;
        #pragma body
        if ((in.mvSectionPosition[mvCutAxis] - mvCutPosition) * mvCutDirection > 0.0) {
            discard_fragment();
        }
        """
}
