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

/// Blender's viewport shading modes.
enum CADShading: String, CaseIterable {
    case solid, xray, wireframe

    var title: String {
        switch self {
        case .solid: "Massiv"
        case .xray: "Röntgen"
        case .wireframe: "Drahtgitter"
        }
    }

    var systemImage: String {
        switch self {
        case .solid: "cube.fill"
        case .xray: "cube.transparent"
        case .wireframe: "cube"
        }
    }
}

/// One step in the design history (Fusion's timeline): what was done and the state before it.
struct CADHistoryEntry: Identifiable {
    let id = UUID()
    let label: String
    let systemImage: String
    let snapshot: [CADShape]
}

/// The editable source of a model, saved next to the library so "Bearbeiten" reopens real
/// shapes instead of a frozen mesh.
struct CADDesign: Codable {
    static let currentVersion = 1
    var version = CADDesign.currentVersion
    var shapes: [CADShape]
    var snapStep: Float?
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
    var shading: CADShading = .solid
    /// Orthographic projection (Fusion/Blender) — no perspective distortion, ideal with the
    /// standard front/side/top views for checking alignment.
    var isOrthographic = false

    /// Done steps, oldest first; each holds the state from before the step.
    private(set) var undoStack: [CADHistoryEntry] = []
    /// Undone steps, most recently undone last; each holds the state from before undoing.
    private(set) var redoStack: [CADHistoryEntry] = []
    /// Bumped on every recorded change; compared against `savedChangeCount` for the
    /// "discard changes?" prompt.
    private var changeCount = 0
    private var savedChangeCount = 0

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasUnsavedChanges: Bool { changeCount != savedChangeCount }
    var visibleShapes: [CADShape] { shapes.filter { !$0.isHidden } }
    var hiddenShapeCount: Int { shapes.count - visibleShapes.count }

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
    func pushUndo(_ label: String = "Bearbeiten", systemImage: String = "pencil") {
        undoStack.append(CADHistoryEntry(label: label, systemImage: systemImage, snapshot: shapes))
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        changeCount += 1
    }

    func undo() {
        guard let entry = undoStack.popLast() else { return }
        redoStack.append(CADHistoryEntry(label: entry.label, systemImage: entry.systemImage, snapshot: shapes))
        restore(entry.snapshot)
    }

    func redo() {
        guard let entry = redoStack.popLast() else { return }
        undoStack.append(CADHistoryEntry(label: entry.label, systemImage: entry.systemImage, snapshot: shapes))
        restore(entry.snapshot)
    }

    /// Jumps along the timeline: `doneCount` is how many of all steps stay applied.
    func jumpToHistory(doneCount: Int) {
        while undoStack.count > doneCount, canUndo { undo() }
        while undoStack.count < doneCount, canRedo { redo() }
    }

    private func restore(_ snapshot: [CADShape]) {
        shapes = snapshot
        changeCount += 1
        if let id = selectedShapeID, !shapes.contains(where: { $0.id == id }) { selectedShapeID = nil }
        multiSelectedIDs = multiSelectedIDs.filter { id in shapes.contains { $0.id == id } }
    }

    /// Records one undo step and applies `mutate` to the selected shape — for inspector edits
    /// (dimension fields, color, parameters), so every change shows up in the timeline.
    func updateSelected(_ label: String, systemImage: String = "slider.horizontal.3", _ mutate: (inout CADShape) -> Void) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        var updated = shapes[index]
        mutate(&updated)
        guard !updated.isSameState(as: shapes[index]) else { return }
        pushUndo(label, systemImage: systemImage)
        shapes[index] = updated
    }

    // MARK: Design persistence

    var design: CADDesign { CADDesign(shapes: shapes, snapStep: snapStep) }

    func load(_ design: CADDesign) {
        shapes = design.shapes
        snapStep = design.snapStep
        undoStack = []
        redoStack = []
        markSaved()
    }

    func markSaved() { savedChangeCount = changeCount }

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
        markSaved()
    }

    func addShape(_ kind: CADShape.Kind) {
        pushUndo("\(kind.displayName) hinzugefügt", systemImage: kind.systemImage)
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
        pushUndo("Text hinzugefügt", systemImage: "textformat")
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
        pushUndo("Text geändert", systemImage: "textformat")
        shapes[index].importedPolygons = polygons
        shapes[index].localSize = CADShape.boundingSize(of: polygons)
        shapes[index].textContent = trimmed
        shapes[index].name = trimmed
    }

    /// Changes the side count of the selected `.polygon` (or point count of a `.star`) —
    /// clamped to `CADShape.polygonSidesRange`.
    func updateSidesSelected(_ sides: Int) {
        guard let shape = selectedShape, let label = shape.sideCountLabel else { return }
        let clamped = min(max(sides, CADShape.polygonSidesRange.lowerBound), CADShape.polygonSidesRange.upperBound)
        updateSelected("\(label): \(clamped)", systemImage: shape.kind.systemImage) {
            $0.sides = clamped
            $0.localSize = CADShape.boundingSize(of: CADShape.proceduralPolygons(kind: $0.kind, sides: clamped))
        }
    }

    /// Changes the corner radius of the selected rounded box. The radius is in the shape's
    /// own (unscaled) millimeters, like the other shape parameters.
    func updateCornerRadiusSelected(_ radius: Float) {
        guard selectedShape?.kind == .roundedBox else { return }
        let clamped = min(max(radius, CADShape.cornerRadiusRange.lowerBound), CADShape.cornerRadiusRange.upperBound)
        updateSelected("Rundung", systemImage: "app") { $0.cornerRadius = clamped }
    }

    func duplicateSelected() {
        guard let shape = selectedShape else { return }
        pushUndo("Dupliziert", systemImage: "plus.square.on.square")
        let copy = shape.copy(offset: SIMD3(15, 0, 15))
        shapes.append(copy)
        selectedShapeID = copy.id
    }

    func deleteSelected() {
        guard let id = selectedShapeID else { return }
        delete(id)
    }

    func delete(_ id: UUID) {
        guard let shape = shapes.first(where: { $0.id == id }) else { return }
        pushUndo("\(shape.name) gelöscht", systemImage: "trash")
        shapes.removeAll { $0.id == id }
        multiSelectedIDs.remove(id)
        if selectedShapeID == id { selectedShapeID = nil }
    }

    func deleteMultiSelected() {
        guard !multiSelectedIDs.isEmpty else { return }
        pushUndo("\(multiSelectedIDs.count) Formen gelöscht", systemImage: "trash")
        shapes.removeAll { multiSelectedIDs.contains($0.id) }
        multiSelectedIDs = []
        selectedShapeID = nil
    }

    // MARK: Outliner

    func select(_ id: UUID) {
        multiSelectedIDs = []
        selectedShapeID = shapes.first(where: { $0.id == id })?.isHidden == false ? id : nil
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = shapes.firstIndex(where: { $0.id == id }), shapes[index].name != trimmed else { return }
        pushUndo("Umbenannt in „\(trimmed)“", systemImage: "character.cursor.ibeam")
        shapes[index].name = trimmed
    }

    func toggleHidden(_ id: UUID) {
        guard let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        let hide = !shapes[index].isHidden
        pushUndo(hide ? "\(shapes[index].name) ausgeblendet" : "\(shapes[index].name) eingeblendet", systemImage: hide ? "eye.slash" : "eye")
        shapes[index].isHidden = hide
        if hide {
            if selectedShapeID == id { selectedShapeID = nil }
            multiSelectedIDs.remove(id)
        }
    }

    func toggleLocked(_ id: UUID) {
        guard let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        let lock = !shapes[index].isLocked
        pushUndo(lock ? "\(shapes[index].name) gesperrt" : "\(shapes[index].name) entsperrt", systemImage: lock ? "lock" : "lock.open")
        shapes[index].isLocked = lock
    }

    func showAll() {
        guard hiddenShapeCount > 0 else { return }
        pushUndo("Alle eingeblendet", systemImage: "eye")
        for index in shapes.indices { shapes[index].isHidden = false }
    }

    // MARK: Patterns

    /// Fusion's rectangular pattern along one axis: `count` total instances (the original
    /// included), `spacing` mm apart from one instance's start to the next.
    func linearPatternSelected(count: Int, axis: CADAxis, spacing: Float) {
        guard let shape = selectedShape, count >= 2 else { return }
        pushUndo("Muster: \(count)× linear", systemImage: "square.grid.3x1.below.line.grid.1x2")
        let direction: SIMD3<Float> = switch axis {
        case .x: SIMD3(1, 0, 0)
        case .y: SIMD3(0, 1, 0)
        case .z: SIMD3(0, 0, 1)
        }
        let copies = (1..<count).map { shape.copy(offset: direction * spacing * Float($0)) }
        shapes.append(contentsOf: copies)
        multiSelectedIDs = Set([shape.id] + copies.map(\.id))
        selectedShapeID = nil
    }

    /// Fusion's circular pattern around the vertical axis through `center`: `count` instances
    /// spread evenly over `totalAngle` degrees, each also turned to face outward like the original.
    func circularPatternSelected(count: Int, totalAngle: Float, center: SIMD3<Float>) {
        guard let shape = selectedShape, count >= 2 else { return }
        pushUndo("Muster: \(count)× kreisförmig", systemImage: "circle.hexagongrid")
        let fullCircle = abs(totalAngle - 360) < 0.01
        let step = (totalAngle * .pi / 180) / Float(fullCircle ? count : count - 1)
        var copies: [CADShape] = []
        for i in 1..<count {
            let angle = step * Float(i)
            let rotation = simd_quatf(angle: angle, axis: SIMD3(0, 1, 0))
            var copy = shape.copy()
            copy.position = center + rotation.act(shape.position - center)
            copy.rotationY = shape.rotationY + angle
            copies.append(copy)
        }
        shapes.append(contentsOf: copies)
        multiSelectedIDs = Set([shape.id] + copies.map(\.id))
        selectedShapeID = nil
    }

    /// Sets the selected shape flush onto the workplane (its bounding-box bottom at y = 0) —
    /// TinkerCAD's "Drop to workplane" (D key), essential on touch where free Y-dragging makes
    /// it easy to leave a shape hovering slightly above the ground.
    func dropSelectedToGround() {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo("Auf Arbeitsebene gelegt", systemImage: "arrow.down.to.line")
        let box = shapes[index].worldBoundingBox()
        shapes[index].position.y -= box.min.y
    }

    /// Adds an exact rotation step to one axis — TinkerCAD's snap-rotate arrows, as a menu of
    /// ±90° steps (the touch-friendly form of precise rotation; free rotation stays on the
    /// two-finger gesture).
    func rotateSelected(axis: CADAxis, byDegrees degrees: Float) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo("Gedreht", systemImage: "rotate.right")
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
        guard visibleShapes.count >= 2 else { return }
        multiSelectedIDs = Set(visibleShapes.map(\.id))
        selectedShapeID = nil
    }

    func toggleSelectedRole() {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        let toHole = shapes[index].role == .solid
        pushUndo(toHole ? "Zu Aussparung" : "Zu fester Form", systemImage: toHole ? "circle.dashed" : "circle.fill")
        shapes[index].role = toHole ? .hole : .solid
    }

    func mirrorSelected(axis: CADAxis) {
        guard let index = shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        pushUndo("Gespiegelt", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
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
        pushUndo("Ausgerichtet", systemImage: "align.horizontal.center")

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

        pushUndo("Gruppiert", systemImage: "square.on.square")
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
        pushUndo("Gruppierung aufgehoben", systemImage: "square.on.square.dashed")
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

private extension CADShape {
    /// Value comparison for "did this inspector edit change anything" (UIColor and meshes
    /// make CADShape non-Equatable as a whole).
    func isSameState(as other: CADShape) -> Bool {
        position == other.position && scale == other.scale
            && rotationX == other.rotationX && rotationY == other.rotationY && rotationZ == other.rotationZ
            && color == other.color && role == other.role && name == other.name
            && sides == other.sides && cornerRadius == other.cornerRadius
            && isHidden == other.isHidden && isLocked == other.isLocked && localSize == other.localSize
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
