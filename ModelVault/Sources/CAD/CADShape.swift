import SceneKit
import UIKit
import simd

struct CADShape: Identifiable {
    enum Kind: String, CaseIterable, Codable {
        case box, roundedBox, cylinder, sphere, cone, pyramid, torus, tube, hemisphere, roof, polygon, star, wedge, text

        var displayName: String {
            switch self {
            case .box: "Quader"
            case .roundedBox: "Abgerundet"
            case .cylinder: "Zylinder"
            case .sphere: "Kugel"
            case .cone: "Kegel"
            case .pyramid: "Pyramide"
            case .torus: "Torus"
            case .tube: "Rohr"
            case .hemisphere: "Halbkugel"
            case .roof: "Dach"
            case .polygon: "Vieleck"
            case .star: "Stern"
            case .wedge: "Keil"
            case .text: "Text"
            }
        }

        var systemImage: String {
            switch self {
            case .box: "cube"
            case .roundedBox: "app"
            case .cylinder: "cylinder"
            case .sphere: "circle.circle"
            case .cone: "cone"
            case .pyramid: "pyramid"
            case .torus: "circle.dashed"
            case .tube: "smallcircle.circle"
            case .hemisphere: "circle.lefthalf.filled"
            case .roof: "triangle"
            case .polygon: "hexagon"
            case .star: "star"
            case .wedge: "triangle.righthalf.filled"
            case .text: "textformat"
            }
        }

        /// Shapes whose mesh isn't a fixed parametric primitive — added via a dedicated flow
        /// (`CADDocument.addTextShape`) rather than `addShape(_:)`, since they need extra input
        /// (the string) before a mesh can even be generated.
        var requiresCustomCreation: Bool {
            self == .text
        }
    }

    enum Role: String, Codable {
        case solid, hole
    }

    let id: UUID
    var kind: Kind
    var role: Role
    var name: String
    var position: SIMD3<Float>
    /// Euler angles in radians, composed X then Y then Z. The touch rotation gesture only
    /// ever drives `rotationY` (a turntable twist is the one 3D rotation that maps naturally
    /// onto a 2-finger gesture) — X/Z are precise-only, set via the inspector's fields/90° steps.
    var rotationX: Float
    var rotationY: Float
    var rotationZ: Float
    var scale: SIMD3<Float>
    var color: UIColor
    /// Set only for a shape that wraps an existing/imported mesh (the fixed base shape when
    /// editing a library model, a Text shape's glyph mesh, or a merged Group) — its local
    /// geometry can't be regenerated from `kind`.
    var importedPolygons: [CSGPolygon]?
    /// The shape's own width/height/depth at scale (1,1,1), in millimeters — reflects its
    /// current geometry (works uniformly for every primitive, including imported/text/polygon
    /// meshes) so the inspector can show and edit exact edge lengths rather than a unitless
    /// multiplier. Cached rather than recomputed on every access (a shape's own bounding box is
    /// read every frame while dragging/scaling), so any mutation that changes the mesh —
    /// `CADDocument.updateTextSelected`/`updateSidesSelected` — must recompute and reassign it,
    /// the same way they reassign `importedPolygons`/`sides`.
    var localSize: SIMD3<Float>
    /// The source string for a `.text` shape — kept alongside `importedPolygons` so the
    /// inspector can re-open a text edit field and regenerate the mesh instead of only ever
    /// showing a frozen glyph mesh.
    var textContent: String?
    /// Side count for a `.polygon` shape, or point count for a `.star` (TinkerCAD's shape
    /// parameters) — `nil` means the kind's default (6 sides / 5 points). Unlike `.text`, these
    /// meshes are cheap enough to regenerate procedurally on every read instead of freezing
    /// them into `importedPolygons`.
    var sides: Int?
    /// Set on a shape produced by `CADDocument.groupSelected()` — the original, still-editable
    /// shapes that were merged, so `ungroupSelected()` can restore them (TinkerCAD's Ungroup).
    var groupedChildren: [CADShape]?
    /// Corner radius in mm for `.roundedBox` (Fusion's fillet, as a shape parameter); nil = default.
    var cornerRadius: Float?
    /// Hidden shapes are neither drawn nor saved (Blender's eye toggle in the outliner).
    var isHidden = false
    /// Locked shapes can be selected but not moved, scaled or rotated by touch.
    var isLocked = false

    static let polygonSidesRange = 3...16
    static let cornerRadiusRange: ClosedRange<Float> = 0.5...9.5
    static let defaultCornerRadius: Float = 3

    init(
        kind: Kind,
        role: Role = .solid,
        name: String? = nil,
        position: SIMD3<Float> = SIMD3(0, 10, 0),
        rotationX: Float = 0,
        rotationY: Float = 0,
        rotationZ: Float = 0,
        scale: SIMD3<Float> = SIMD3(1, 1, 1),
        color: UIColor,
        importedPolygons: [CSGPolygon]? = nil,
        textContent: String? = nil,
        sides: Int? = nil,
        cornerRadius: Float? = nil,
        groupedChildren: [CADShape]? = nil
    ) {
        self.id = UUID()
        self.cornerRadius = cornerRadius
        self.kind = kind
        self.role = role
        self.name = name ?? kind.displayName
        self.position = position
        self.rotationX = rotationX
        self.rotationY = rotationY
        self.rotationZ = rotationZ
        self.scale = scale
        self.color = color
        self.importedPolygons = importedPolygons
        self.sides = sides
        self.localSize = CADShape.boundingSize(of: importedPolygons ?? CADShape.proceduralPolygons(kind: kind, sides: sides, cornerRadius: cornerRadius))
        self.textContent = textContent
        self.groupedChildren = groupedChildren
    }

    /// Whether this kind exposes the `sides` parameter, and what it's called there.
    var sideCountLabel: String? {
        switch kind {
        case .polygon: "Seiten"
        case .star: "Zacken"
        default: nil
        }
    }

    var defaultSideCount: Int {
        kind == .star ? 5 : 6
    }

    var localPolygons: [CSGPolygon] {
        importedPolygons ?? CADShape.proceduralPolygons(kind: kind, sides: sides, cornerRadius: cornerRadius)
    }

    /// A fresh copy with a new identity — duplicates, patterns and pasted shapes must never
    /// share an ID, or selection and the scene's node lookup would confuse them.
    func copy(offset: SIMD3<Float> = .zero) -> CADShape {
        var copy = CADShape(
            kind: kind, role: role, name: name, position: position + offset,
            rotationX: rotationX, rotationY: rotationY, rotationZ: rotationZ,
            scale: scale, color: color, importedPolygons: importedPolygons,
            textContent: textContent, sides: sides, cornerRadius: cornerRadius,
            groupedChildren: groupedChildren
        )
        copy.isLocked = isLocked
        return copy
    }

    static func proceduralPolygons(kind: Kind, sides: Int?, cornerRadius: Float? = nil) -> [CSGPolygon] {
        switch kind {
        case .roundedBox:
            let radius = min(max(cornerRadius ?? defaultCornerRadius, cornerRadiusRange.lowerBound), cornerRadiusRange.upperBound)
            return CSGPrimitive.roundedBox(radius: radius)
        case .polygon:
            let clamped = min(max(sides ?? 6, polygonSidesRange.lowerBound), polygonSidesRange.upperBound)
            return CSGPrimitive.polygonPrism(sides: clamped)
        case .star:
            let clamped = min(max(sides ?? 5, polygonSidesRange.lowerBound), polygonSidesRange.upperBound)
            return CSGPrimitive.star(points: clamped)
        default:
            return CSGPrimitive.polygons(for: kind)
        }
    }

    /// Combined orientation: X rotates first, then Y, then Z.
    var orientation: simd_quatf {
        simd_quatf(angle: rotationZ, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: rotationY, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: rotationX, axis: SIMD3(1, 0, 0))
    }

    /// Current width/height/depth in millimeters, following `scale` — ignores rotation (this is
    /// the shape's own local-axis size, what the dimension fields show and edit).
    var worldSize: SIMD3<Float> {
        SIMD3(abs(localSize.x * scale.x), abs(localSize.y * scale.y), abs(localSize.z * scale.z))
    }

    /// The true axis-aligned world-space bounding box, accounting for rotation — used for
    /// alignment, since two rotated shapes can't just be lined up by `worldSize` alone.
    func worldBoundingBox() -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        let half = worldSize / 2
        let rotation = orientation
        var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for sx in [-half.x, half.x] {
            for sy in [-half.y, half.y] {
                for sz in [-half.z, half.z] {
                    let corner = position + rotation.act(SIMD3(sx, sy, sz))
                    minPoint = simd_min(minPoint, corner)
                    maxPoint = simd_max(maxPoint, corner)
                }
            }
        }
        return (minPoint, maxPoint)
    }

    static func boundingSize(of polygons: [CSGPolygon]) -> SIMD3<Float> {
        var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for polygon in polygons {
            for vertex in polygon.vertices {
                minPoint = simd_min(minPoint, vertex.position)
                maxPoint = simd_max(maxPoint, vertex.position)
            }
        }
        guard minPoint.x <= maxPoint.x else { return SIMD3(1, 1, 1) }
        let size = maxPoint - minPoint
        return SIMD3(max(size.x, 1e-3), max(size.y, 1e-3), max(size.z, 1e-3))
    }

    func worldPolygons() -> [CSGPolygon] {
        let rotation = orientation
        let safeScale = SIMD3(
            abs(scale.x) > 1e-6 ? scale.x : 1e-6,
            abs(scale.y) > 1e-6 ? scale.y : 1e-6,
            abs(scale.z) > 1e-6 ? scale.z : 1e-6
        )
        // Mirroring (an odd number of negative scale axes, from the "Spiegeln" tool) reverses
        // handedness: recomputing a polygon's plane from mirrored positions in the SAME vertex
        // order yields an inward-facing normal. Reversing the vertex order compensates, exactly
        // like CSGPolygon.flipped() — verified against a standalone winding + CSG-subtract test.
        let negativeAxisCount = [safeScale.x, safeScale.y, safeScale.z].filter { $0 < 0 }.count
        let isMirrored = negativeAxisCount % 2 == 1

        return localPolygons.map { polygon in
            var transformed = polygon.vertices.map { v -> CSGVertex in
                let scaledPosition = v.position * safeScale
                let worldPosition = rotation.act(scaledPosition) + position
                let unscaledNormal = v.normal / safeScale
                let worldNormal = simd_normalize(rotation.act(unscaledNormal))
                return CSGVertex(position: worldPosition, normal: worldNormal)
            }
            if isMirrored { transformed.reverse() }
            return CSGPolygon(vertices: transformed)
        }
    }

    /// A cheap per-shape preview node (not boolean-merged) for live editing feedback.
    func makePreviewNode() -> SCNNode {
        let geometry = localPolygons.toSCNGeometry(color: color)
        let node = SCNNode(geometry: geometry)
        node.simdPosition = position
        node.simdOrientation = orientation
        node.simdScale = scale
        // Solids render fully opaque: any transparency puts the double-sided mesh into
        // SceneKit's sorted transparent pass, where self-overlapping faces (cylinder front vs.
        // back wall) draw in the wrong order and leave jagged artifacts.
        node.opacity = role == .hole ? 0.45 : 1.0
        node.name = id.uuidString
        return node
    }
}

// MARK: - Persistence

/// Shapes are saved as part of an editable design (`CADDesign`). Imported meshes (base models,
/// text glyphs, groups) are packed as raw Float32 data — JSON number arrays would be ~5× larger.
extension CADShape: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, role, name, position, rotation, scale, color, mesh, localSize
        case textContent, sides, cornerRadius, groupedChildren, isHidden, isLocked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        role = try c.decode(Role.self, forKey: .role)
        name = try c.decode(String.self, forKey: .name)
        position = try c.decode(SIMD3<Float>.self, forKey: .position)
        let rotation = try c.decode(SIMD3<Float>.self, forKey: .rotation)
        rotationX = rotation.x
        rotationY = rotation.y
        rotationZ = rotation.z
        scale = try c.decode(SIMD3<Float>.self, forKey: .scale)
        let rgba = try c.decode([CGFloat].self, forKey: .color)
        color = rgba.count == 4 ? UIColor(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3]) : .systemBlue
        importedPolygons = try c.decodeIfPresent(Data.self, forKey: .mesh).map(CSGPolygon.unpack)
        textContent = try c.decodeIfPresent(String.self, forKey: .textContent)
        sides = try c.decodeIfPresent(Int.self, forKey: .sides)
        cornerRadius = try c.decodeIfPresent(Float.self, forKey: .cornerRadius)
        groupedChildren = try c.decodeIfPresent([CADShape].self, forKey: .groupedChildren)
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        localSize = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .localSize)
            ?? CADShape.boundingSize(of: importedPolygons ?? CADShape.proceduralPolygons(kind: kind, sides: sides, cornerRadius: cornerRadius))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(role, forKey: .role)
        try c.encode(name, forKey: .name)
        try c.encode(position, forKey: .position)
        try c.encode(SIMD3(rotationX, rotationY, rotationZ), forKey: .rotation)
        try c.encode(scale, forKey: .scale)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        try c.encode([r, g, b, a], forKey: .color)
        try c.encodeIfPresent(importedPolygons.map(CSGPolygon.pack), forKey: .mesh)
        try c.encode(localSize, forKey: .localSize)
        try c.encodeIfPresent(textContent, forKey: .textContent)
        try c.encodeIfPresent(sides, forKey: .sides)
        try c.encodeIfPresent(cornerRadius, forKey: .cornerRadius)
        try c.encodeIfPresent(groupedChildren, forKey: .groupedChildren)
        if isHidden { try c.encode(true, forKey: .isHidden) }
        if isLocked { try c.encode(true, forKey: .isLocked) }
    }
}

extension CSGPolygon {
    /// Layout: per polygon a vertex count, then 6 floats (position, normal) per vertex.
    static func pack(_ polygons: [CSGPolygon]) -> Data {
        var floats: [Float] = []
        floats.reserveCapacity(polygons.count * 19)
        for polygon in polygons {
            floats.append(Float(polygon.vertices.count))
            for v in polygon.vertices {
                floats += [v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z]
            }
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func unpack(_ data: Data) -> [CSGPolygon] {
        let floats: [Float] = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var polygons: [CSGPolygon] = []
        var i = 0
        while i < floats.count {
            let count = Int(floats[i])
            i += 1
            guard count >= 3, i + count * 6 <= floats.count else { break }
            var vertices: [CSGVertex] = []
            vertices.reserveCapacity(count)
            for _ in 0..<count {
                vertices.append(CSGVertex(
                    position: SIMD3(floats[i], floats[i + 1], floats[i + 2]),
                    normal: SIMD3(floats[i + 3], floats[i + 4], floats[i + 5])
                ))
                i += 6
            }
            polygons.append(CSGPolygon(vertices: vertices))
        }
        return polygons
    }
}
