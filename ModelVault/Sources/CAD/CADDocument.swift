import SceneKit
import UIKit
import Observation
import simd

private let cadShapeColors: [UIColor] = [
    UIColor.systemBlue, UIColor.systemTeal, UIColor.systemIndigo,
    UIColor.systemGreen, UIColor.systemPurple, UIColor.systemOrange,
]

enum CADAxis {
    case x, y, z
}

enum CADAlignEdge {
    case min, center, max
}

@MainActor
@Observable
final class CADDocument {
    var shapes: [CADShape] = []
    var selectedShapeID: UUID?
    /// Long-press-toggled selection used for multi-object tools (Align, Group, Mirror) — kept
    /// separate from `selectedShapeID` so the existing tap-to-select-and-manipulate flow (drag,
    /// pinch, rotate, dimension fields) is unaffected.
    var multiSelectedIDs: Set<UUID> = []
    /// TinkerCAD's "Snap Grid" — nil means off (free positioning), otherwise the mm step that
    /// dragged positions and new-shape placement round to. Read by `CADSceneView` during pan and
    /// applied here for the initial `addShape`/`addTextShape` position.
    var snapStep: Float?
    /// TinkerCAD's Ruler — when on, the scene draws the whole design's outer dimensions along
    /// the axes (and the selected shape's distance from the origin).
    var showDesignRuler = false

    private var undoStack: [[CADShape]] = []
    private var redoStack: [[CADShape]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedShape: CADShape? {
        get { shapes.first { $0.id == selectedShapeID } }
        set {
            guard let newValue, let index = shapes.firstIndex(where: { $0.id == newValue.id }) else { return }
            shapes[index] = newValue
        }
    }

    var isEmpty: Bool { shapes.isEmpty }

    /// Snapshots the current shape list so `undo()` can restore it — call before any
    /// user-initiated mutation (add/delete/duplicate/mirror/align/group, or the start of a
    /// drag/pinch/rotate gesture), not on every incremental change within one gesture.
    func pushUndo() {
        undoStack.append(shapes)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(shapes)
        shapes = previous
        selectedShapeID = nil
        multiSelectedIDs = []
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(shapes)
        shapes = next
        selectedShapeID = nil
        multiSelectedIDs = []
    }

    /// Loads an existing model's mesh as a fixed, non-deletable-in-kind base shape so the
    /// editor can extend/modify a model that's already in the library.
    func loadBase(from scene: SCNScene) {
        var polygons: [CSGPolygon] = []
        scene.rootNode.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry else { return }
            let worldTransform = node.simdWorldTransform
            let localPolygons = geometry.toCSGPolygons()
            polygons += localPolygons.map { polygon in
                CSGPolygon(vertices: polygon.vertices.map { v in
                    let worldPos = (worldTransform * SIMD4(v.position, 1)).xyz
                    let normalMatrix = simd_float3x3(
                        SIMD3(worldTransform.columns.0.x, worldTransform.columns.0.y, worldTransform.columns.0.z),
                        SIMD3(worldTransform.columns.1.x, worldTransform.columns.1.y, worldTransform.columns.1.z),
                        SIMD3(worldTransform.columns.2.x, worldTransform.columns.2.y, worldTransform.columns.2.z)
                    )
                    let worldNormal = simd_normalize(normalMatrix * v.normal)
                    return CSGVertex(position: worldPos, normal: worldNormal)
                })
            }
        }
        guard !polygons.isEmpty else { return }
        let base = CADShape(
            kind: .box,
            role: .solid,
            name: "Basis-Modell",
            position: SIMD3(0, 0, 0),
            color: UIColor(white: 0.82, alpha: 1),
            importedPolygons: polygons
        )
        shapes.append(base)
    }

    func addShape(_ kind: CADShape.Kind) {
        pushUndo()
        let color = cadShapeColors[shapes.count % cadShapeColors.count]
        var shape = CADShape(kind: kind, color: color)
        // New shapes rest ON the workplane (TinkerCAD behavior) — flat shapes like the star
        // would otherwise float at the default spawn height.
        shape.position.y = shape.localSize.y / 2
        shapes.append(shape)
        selectedShapeID = shape.id
    }

    /// Adds a `.text` shape from a user-typed string — `.text`'s mesh can't be generated from
    /// `kind` alone (see `CADShape.Kind.requiresCustomCreation`), so it's built here up front.
    func addTextShape(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let polygons = CSGPrimitive.polygons(forText: trimmed)
        guard !polygons.isEmpty else { return }
        pushUndo()
        let color = cadShapeColors[shapes.count % cadShapeColors.count]
        var shape = CADShape(kind: .text, name: trimmed, color: color, importedPolygons: polygons, textContent: trimmed)
        shape.position.y = shape.localSize.y / 2
        shapes.append(shape)
        selectedShapeID = shape.id
    }

    /// Regenerates the mesh of the selected `.text` shape from a new string — the inspector's
    /// text-edit field calls this instead of mutating `textContent` directly, since the mesh has
    /// to be rebuilt to match.
    func updateTextSelected(_ text: String) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }), shapes[index].kind == .text else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let polygons = CSGPrimitive.polygons(forText: trimmed)
        guard !polygons.isEmpty else { return }
        pushUndo()
        shapes[index].importedPolygons = polygons
        shapes[index].localSize = CADShape.boundingSize(of: polygons)
        shapes[index].textContent = trimmed
        shapes[index].name = trimmed
    }

    /// Changes the side count of the selected `.polygon` (or point count of a `.star`) —
    /// clamped to `CADShape.polygonSidesRange`. Unlike text, these meshes are cheap to
    /// regenerate, so this isn't undo-tracked, matching the dimension fields' behavior.
    func updateSidesSelected(_ sides: Int) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }),
              shapes[index].sideCountLabel != nil else { return }
        let clamped = min(max(sides, CADShape.polygonSidesRange.lowerBound), CADShape.polygonSidesRange.upperBound)
        shapes[index].sides = clamped
        shapes[index].localSize = CADShape.boundingSize(of: CADShape.proceduralPolygons(kind: shapes[index].kind, sides: clamped))
    }

    func duplicateSelected() {
        guard let shape = selectedShape else { return }
        pushUndo()
        let copy = CADShape(
            kind: shape.kind,
            role: shape.role,
            name: shape.name,
            position: shape.position + SIMD3(15, 0, 15),
            rotationX: shape.rotationX,
            rotationY: shape.rotationY,
            rotationZ: shape.rotationZ,
            scale: shape.scale,
            color: shape.color,
            importedPolygons: shape.importedPolygons,
            textContent: shape.textContent,
            sides: shape.sides,
            groupedChildren: shape.groupedChildren
        )
        shapes.append(copy)
        selectedShapeID = copy.id
    }

    func deleteSelected() {
        guard let id = selectedShapeID else { return }
        pushUndo()
        shapes.removeAll { $0.id == id }
        multiSelectedIDs.remove(id)
        selectedShapeID = nil
    }

    /// Sets the selected shape flush onto the workplane (its bounding-box bottom at y = 0) —
    /// TinkerCAD's "Drop to workplane" (D key), essential on touch where free Y-dragging makes
    /// it easy to leave a shape hovering slightly above the ground.
    func dropSelectedToGround() {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo()
        let box = shapes[index].worldBoundingBox()
        shapes[index].position.y -= box.min.y
    }

    /// Adds an exact rotation step to one axis — TinkerCAD's snap-rotate arrows, as a menu of
    /// ±90° steps (the touch-friendly form of precise rotation; free rotation stays on the
    /// two-finger gesture).
    func rotateSelected(axis: CADAxis, byDegrees degrees: Float) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo()
        let radians = degrees * .pi / 180
        switch axis {
        case .x: shapes[index].rotationX += radians
        case .y: shapes[index].rotationY += radians
        case .z: shapes[index].rotationZ += radians
        }
    }

    /// Multi-selects every shape at once (TinkerCAD's Select All) — the fast path to "group the
    /// whole design", instead of long-pressing each shape individually.
    func selectAllForMultiSelect() {
        guard shapes.count >= 2 else { return }
        multiSelectedIDs = Set(shapes.map(\.id))
        selectedShapeID = nil
    }

    func toggleSelectedRole() {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo()
        shapes[index].role = shapes[index].role == .solid ? .hole : .solid
    }

    func mirrorSelected(axis: CADAxis) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo()
        switch axis {
        case .x: shapes[index].scale.x *= -1
        case .y: shapes[index].scale.y *= -1
        case .z: shapes[index].scale.z *= -1
        }
    }

    func toggleMultiSelect(_ id: UUID) {
        if multiSelectedIDs.contains(id) {
            multiSelectedIDs.remove(id)
        } else {
            multiSelectedIDs.insert(id)
        }
    }

    func clearMultiSelect() {
        multiSelectedIDs.removeAll()
    }

    /// Lines up every multi-selected shape's bounding box edge/center along one axis — TinkerCAD's
    /// Align tool. Needs at least two shapes selected.
    func alignSelected(axis: CADAxis, edge: CADAlignEdge) {
        guard multiSelectedIDs.count >= 2 else { return }
        pushUndo()

        let indices = shapes.indices.filter { multiSelectedIDs.contains(shapes[$0].id) }
        let boxes = indices.map { shapes[$0].worldBoundingBox() }
        let mins = boxes.map { axisValue($0.min, axis) }
        let maxs = boxes.map { axisValue($0.max, axis) }

        let target: Float
        switch edge {
        case .min: target = mins.min() ?? 0
        case .max: target = maxs.max() ?? 0
        case .center: target = ((mins.min() ?? 0) + (maxs.max() ?? 0)) / 2
        }

        for (offset, index) in indices.enumerated() {
            let currentMin = mins[offset]
            let currentMax = maxs[offset]
            let delta: Float
            switch edge {
            case .min: delta = target - currentMin
            case .max: delta = target - currentMax
            case .center: delta = target - (currentMin + currentMax) / 2
            }
            switch axis {
            case .x: shapes[index].position.x += delta
            case .y: shapes[index].position.y += delta
            case .z: shapes[index].position.z += delta
            }
        }
    }

    /// Boolean-merges the multi-selected shapes (solid ∪ minus hole ∪, same rule as the final
    /// save) into a single new shape immediately — TinkerCAD's Group.
    func groupSelected() {
        guard multiSelectedIDs.count >= 2 else { return }
        let selected = shapes.filter { multiSelectedIDs.contains($0.id) }
        let merged = selected.mergedPolygons()
        guard !merged.isEmpty else { return }

        pushUndo()
        let representativeColor = selected.first { $0.role == .solid }?.color ?? .systemBlue
        shapes.removeAll { multiSelectedIDs.contains($0.id) }
        let grouped = CADShape(
            kind: .box,
            role: .solid,
            name: "Gruppe",
            position: SIMD3(0, 0, 0),
            color: representativeColor,
            importedPolygons: merged,
            groupedChildren: selected
        )
        shapes.append(grouped)
        multiSelectedIDs.removeAll()
        selectedShapeID = grouped.id
    }

    /// Restores a group's original constituent shapes — TinkerCAD's Ungroup. Only available on a
    /// shape that was itself produced by `groupSelected()` (its `groupedChildren` is non-nil);
    /// there's no way to decompose an arbitrary imported/merged mesh back into parts.
    func ungroupSelected() {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }),
              let children = shapes[index].groupedChildren else { return }
        pushUndo()
        shapes.remove(at: index)
        shapes.append(contentsOf: children)
        multiSelectedIDs = Set(children.map(\.id))
        selectedShapeID = nil
    }

    /// Rounds `value` to the nearest multiple of `step` — TinkerCAD's Snap Grid. `nil`/non-positive
    /// step means snapping is off and `value` passes through unchanged.
    static func snapped(_ value: Float, to step: Float?) -> Float {
        guard let step, step > 0 else { return value }
        return (value / step).rounded() * step
    }

    private func axisValue(_ v: SIMD3<Float>, _ axis: CADAxis) -> Float {
        switch axis {
        case .x: v.x
        case .y: v.y
        case .z: v.z
        }
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension Array where Element == CADShape {
    /// Boolean-merges everything: union of all solids, minus the union of all holes. A pure
    /// function over plain value types (not a CADDocument method) so it can run off the main
    /// actor — for a complex mesh this BSP-based CSG can take seconds, and blocking the main
    /// thread would freeze the UI (even the "merging…" progress spinner would stop animating).
    func mergedPolygons() -> [CSGPolygon] {
        let solids = filter { $0.role == .solid }
        let holes = filter { $0.role == .hole }
        guard !solids.isEmpty else { return [] }

        var combinedSolid = solids[0].worldPolygons()
        for shape in solids.dropFirst() {
            combinedSolid = CSG.union(combinedSolid, shape.worldPolygons())
        }

        guard !holes.isEmpty else { return combinedSolid }

        var combinedHole = holes[0].worldPolygons()
        for shape in holes.dropFirst() {
            combinedHole = CSG.union(combinedHole, shape.worldPolygons())
        }
        return CSG.subtract(combinedSolid, combinedHole)
    }
}
