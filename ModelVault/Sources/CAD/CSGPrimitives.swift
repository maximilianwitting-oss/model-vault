import SceneKit
import Metal
import UIKit
import simd

/// Generates well-formed manifold primitive meshes as CSG polygon soups, sized in real
/// millimeters (this is a 3D-printing-oriented editor, so exported dimensions must be true
/// to scale — nothing here gets normalized away before saving).
///
/// Winding matters: CSG boolean correctness depends on each polygon's plane normal (derived
/// from vertex order via cross product), independent of the per-vertex shading normal. Every
/// face order below was verified numerically to produce an outward-pointing plane normal —
/// don't reorder vertices without rechecking that.
enum CSGPrimitive {
    static func polygons(for kind: CADShape.Kind) -> [CSGPolygon] {
        switch kind {
        case .box: box()
        case .roundedBox: roundedBox(radius: CADShape.defaultCornerRadius)
        case .cylinder: cylinder()
        case .sphere: sphere()
        case .cone: cone()
        case .pyramid: pyramid()
        case .torus: torus()
        case .tube: tube()
        case .hemisphere: hemisphere()
        case .roof: roof()
        case .polygon: polygonPrism(sides: 6)
        case .star: star()
        case .wedge: wedge()
        // `.text` always ships with `importedPolygons` set by `CADDocument.addTextShape` — this
        // branch only exists to keep the switch exhaustive (e.g. if a `.text` shape is ever
        // constructed without a mesh, it renders as a small flat placeholder instead of empty).
        case .text: box(size: SIMD3(20, 4, 10))
        }
    }

    static func box(size: SIMD3<Float> = SIMD3(20, 20, 20)) -> [CSGPolygon] {
        let half = size / 2
        func corner(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> {
            SIMD3(x * half.x, y * half.y, z * half.z)
        }
        let faces: [(SIMD3<Float>, [(Float, Float, Float)])] = [
            (SIMD3(-1, 0, 0), [(-1, -1, -1), (-1, -1, 1), (-1, 1, 1), (-1, 1, -1)]),
            (SIMD3(1, 0, 0), [(1, -1, 1), (1, -1, -1), (1, 1, -1), (1, 1, 1)]),
            (SIMD3(0, -1, 0), [(-1, -1, -1), (1, -1, -1), (1, -1, 1), (-1, -1, 1)]),
            (SIMD3(0, 1, 0), [(-1, 1, 1), (1, 1, 1), (1, 1, -1), (-1, 1, -1)]),
            (SIMD3(0, 0, -1), [(1, -1, -1), (-1, -1, -1), (-1, 1, -1), (1, 1, -1)]),
            (SIMD3(0, 0, 1), [(-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]),
        ]
        return faces.map { normal, pts in
            CSGPolygon(vertices: pts.map { p in CSGVertex(position: corner(p.0, p.1, p.2), normal: normal) })
        }
    }

    /// A box with every edge and corner rounded by `radius` — Fusion's fillet as a primitive.
    /// Each face is a grid whose points are pushed onto the rounded surface: points in the flat
    /// middle stay put, points near an edge are projected onto the edge's quarter-cylinder or
    /// the corner's eighth-sphere. Neighbouring faces share their border points exactly, so the
    /// result is watertight. Emitted as triangles because the projected quads aren't planar.
    static func roundedBox(size: SIMD3<Float> = SIMD3(20, 20, 20), radius: Float, segments: Int = 3) -> [CSGPolygon] {
        let half = size / 2
        let r = min(radius, half.min() - 0.01)
        guard r > 0.01 else { return box(size: size) }
        let inner = half - SIMD3(repeating: r)

        func coordinates(_ h: Float) -> [Float] {
            let low = (0...segments).map { -h + r * (1 - cos(Float($0) / Float(segments) * .pi / 2)) }
            let high = low.reversed().map { -$0 }
            return low + high
        }
        func project(_ p: SIMD3<Float>) -> CSGVertex {
            let core = simd_clamp(p, -inner, inner)
            let offset = p - core
            let length = simd_length(offset)
            let normal = length > 1e-6 ? offset / length : SIMD3(0, 1, 0)
            return CSGVertex(position: core + normal * r, normal: normal)
        }

        // (normal, u, v) with u × v = normal, so each grid quad winds counter-clockwise outward.
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)),
            (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0)),
        ]
        var polygons: [CSGPolygon] = []
        for (n, u, v) in faces {
            let us = coordinates(simd_dot(abs(u), half))
            let vs = coordinates(simd_dot(abs(v), half))
            let depth = simd_dot(abs(n), half)
            func point(_ i: Int, _ j: Int) -> CSGVertex { project(n * depth + u * us[i] + v * vs[j]) }
            for i in 0..<(us.count - 1) {
                for j in 0..<(vs.count - 1) {
                    let a = point(i, j), b = point(i + 1, j), c = point(i + 1, j + 1), d = point(i, j + 1)
                    for triangle in [[a, b, c], [a, c, d]] {
                        let area = simd_length(simd_cross(triangle[1].position - triangle[0].position, triangle[2].position - triangle[0].position))
                        if area > 1e-7 { polygons.append(CSGPolygon(vertices: triangle)) }
                    }
                }
            }
        }
        return polygons
    }

    static func sphere(radius: Float = 10, segments: Int = 24, rings: Int = 14) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        func vertex(_ theta: Float, _ phi: Float) -> CSGVertex {
            let dir = SIMD3<Float>(cos(theta) * sin(phi), cos(phi), sin(theta) * sin(phi))
            return CSGVertex(position: dir * radius, normal: dir)
        }
        for i in 0..<segments {
            let theta0 = Float(i) / Float(segments) * 2 * .pi
            let theta1 = Float(i + 1) / Float(segments) * 2 * .pi
            for j in 0..<rings {
                let phi0 = Float(j) / Float(rings) * .pi
                let phi1 = Float(j + 1) / Float(rings) * .pi
                var verts: [CSGVertex] = []
                verts.append(vertex(theta0, phi0))
                if j > 0 { verts.append(vertex(theta1, phi0)) }
                if j < rings - 1 { verts.append(vertex(theta1, phi1)) }
                verts.append(vertex(theta0, phi1))
                if verts.count >= 3 {
                    polygons.append(CSGPolygon(vertices: verts))
                }
            }
        }
        return polygons
    }

    static func hemisphere(radius: Float = 10, segments: Int = 24, rings: Int = 7) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        func vertex(_ theta: Float, _ phi: Float) -> CSGVertex {
            let dir = SIMD3<Float>(cos(theta) * sin(phi), cos(phi), sin(theta) * sin(phi))
            return CSGVertex(position: dir * radius, normal: dir)
        }
        func rim(_ theta: Float) -> SIMD3<Float> {
            SIMD3(cos(theta) * radius, 0, sin(theta) * radius)
        }
        for i in 0..<segments {
            let theta0 = Float(i) / Float(segments) * 2 * .pi
            let theta1 = Float(i + 1) / Float(segments) * 2 * .pi
            for j in 0..<rings {
                let phi0 = Float(j) / Float(rings) * (.pi / 2)
                let phi1 = Float(j + 1) / Float(rings) * (.pi / 2)
                var verts: [CSGVertex] = []
                verts.append(vertex(theta0, phi0))
                if j > 0 { verts.append(vertex(theta1, phi0)) }
                verts.append(vertex(theta1, phi1))
                verts.append(vertex(theta0, phi1))
                if verts.count >= 3 {
                    polygons.append(CSGPolygon(vertices: verts))
                }
            }
            // Flat base disk (fan from center), same order pattern as cylinder's bottom cap.
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: SIMD3(0, 0, 0), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: rim(theta0), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: rim(theta1), normal: SIMD3(0, -1, 0)),
            ]))
        }
        return polygons
    }

    static func cylinder(radius: Float = 10, height: Float = 20, segments: Int = 32) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let halfHeight = height / 2
        let bottomCenter = SIMD3<Float>(0, -halfHeight, 0)
        let topCenter = SIMD3<Float>(0, halfHeight, 0)
        func point(_ angle: Float, _ y: Float) -> SIMD3<Float> {
            SIMD3(cos(angle) * radius, y, sin(angle) * radius)
        }
        for i in 0..<segments {
            let t0 = Float(i) / Float(segments) * 2 * .pi
            let t1 = Float(i + 1) / Float(segments) * 2 * .pi

            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: bottomCenter, normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t0, -halfHeight), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t1, -halfHeight), normal: SIMD3(0, -1, 0)),
            ]))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: topCenter, normal: SIMD3(0, 1, 0)),
                CSGVertex(position: point(t1, halfHeight), normal: SIMD3(0, 1, 0)),
                CSGVertex(position: point(t0, halfHeight), normal: SIMD3(0, 1, 0)),
            ]))

            let n0 = simd_normalize(SIMD3<Float>(cos(t0), 0, sin(t0)))
            let n1 = simd_normalize(SIMD3<Float>(cos(t1), 0, sin(t1)))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: point(t0, halfHeight), normal: n0),
                CSGVertex(position: point(t1, halfHeight), normal: n1),
                CSGVertex(position: point(t1, -halfHeight), normal: n1),
                CSGVertex(position: point(t0, -halfHeight), normal: n0),
            ]))
        }
        return polygons
    }

    /// A cylinder-like shape with flat (faceted) side normals instead of smooth ones — used
    /// directly for low-segment "N-gon prism" shapes like the hexagonal prism.
    static func polygonPrism(radius: Float = 10, height: Float = 20, sides: Int) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let halfHeight = height / 2
        let bottomCenter = SIMD3<Float>(0, -halfHeight, 0)
        let topCenter = SIMD3<Float>(0, halfHeight, 0)
        func point(_ angle: Float, _ y: Float) -> SIMD3<Float> {
            SIMD3(cos(angle) * radius, y, sin(angle) * radius)
        }
        for i in 0..<sides {
            let t0 = Float(i) / Float(sides) * 2 * .pi
            let t1 = Float(i + 1) / Float(sides) * 2 * .pi

            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: bottomCenter, normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t0, -halfHeight), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t1, -halfHeight), normal: SIMD3(0, -1, 0)),
            ]))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: topCenter, normal: SIMD3(0, 1, 0)),
                CSGVertex(position: point(t1, halfHeight), normal: SIMD3(0, 1, 0)),
                CSGVertex(position: point(t0, halfHeight), normal: SIMD3(0, 1, 0)),
            ]))

            let a = point(t0, halfHeight)
            let b = point(t1, halfHeight)
            let flatNormal = CSGMath.faceNormal(a, b, point(t1, -halfHeight))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: a, normal: flatNormal),
                CSGVertex(position: b, normal: flatNormal),
                CSGVertex(position: point(t1, -halfHeight), normal: flatNormal),
                CSGVertex(position: point(t0, -halfHeight), normal: flatNormal),
            ]))
        }
        return polygons
    }

    static func cone(radius: Float = 10, height: Float = 20, segments: Int = 32) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let halfHeight = height / 2
        let apex = SIMD3<Float>(0, halfHeight, 0)
        let baseCenter = SIMD3<Float>(0, -halfHeight, 0)
        func point(_ angle: Float) -> SIMD3<Float> {
            SIMD3(cos(angle) * radius, -halfHeight, sin(angle) * radius)
        }
        for i in 0..<segments {
            let t0 = Float(i) / Float(segments) * 2 * .pi
            let t1 = Float(i + 1) / Float(segments) * 2 * .pi

            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: baseCenter, normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t0), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: point(t1), normal: SIMD3(0, -1, 0)),
            ]))

            let mid = (t0 + t1) / 2
            let sideNormal = simd_normalize(SIMD3<Float>(cos(mid), radius / height, sin(mid)))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: point(t1), normal: sideNormal),
                CSGVertex(position: point(t0), normal: sideNormal),
                CSGVertex(position: apex, normal: sideNormal),
            ]))
        }
        return polygons
    }

    /// A faceted pyramid — a low-poly cone with a straight-sided (not circular) base and an
    /// exact flat normal per side face rather than a smoothly-varying one.
    static func pyramid(baseRadius: Float = 12, height: Float = 20, sides: Int = 4) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let apex = SIMD3<Float>(0, height / 2, 0)
        let baseY = -height / 2
        func point(_ i: Int) -> SIMD3<Float> {
            let angle = Float(i) / Float(sides) * 2 * .pi + .pi / Float(sides)
            return SIMD3(cos(angle) * baseRadius, baseY, sin(angle) * baseRadius)
        }
        var baseVerts: [CSGVertex] = []
        for i in 0..<sides {
            baseVerts.append(CSGVertex(position: point(i), normal: SIMD3(0, -1, 0)))
        }
        polygons.append(CSGPolygon(vertices: baseVerts))

        for i in 0..<sides {
            let p0 = point(i)
            let p1 = point((i + 1) % sides)
            let normal = CSGMath.faceNormal(p1, p0, apex)
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: p1, normal: normal),
                CSGVertex(position: p0, normal: normal),
                CSGVertex(position: apex, normal: normal),
            ]))
        }
        return polygons
    }

    static func torus(majorRadius: Float = 8, minorRadius: Float = 3, majorSegments: Int = 32, minorSegments: Int = 16) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        func point(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let ringRadius = majorRadius + minorRadius * cos(v)
            return SIMD3(ringRadius * cos(u), minorRadius * sin(v), ringRadius * sin(u))
        }
        func normal(_ u: Float, _ v: Float) -> SIMD3<Float> {
            SIMD3(cos(v) * cos(u), sin(v), cos(v) * sin(u))
        }
        for i in 0..<majorSegments {
            let u0 = Float(i) / Float(majorSegments) * 2 * .pi
            let u1 = Float(i + 1) / Float(majorSegments) * 2 * .pi
            for j in 0..<minorSegments {
                let v0 = Float(j) / Float(minorSegments) * 2 * .pi
                let v1 = Float(j + 1) / Float(minorSegments) * 2 * .pi

                polygons.append(CSGPolygon(vertices: [
                    CSGVertex(position: point(u0, v1), normal: normal(u0, v1)),
                    CSGVertex(position: point(u1, v1), normal: normal(u1, v1)),
                    CSGVertex(position: point(u1, v0), normal: normal(u1, v0)),
                    CSGVertex(position: point(u0, v0), normal: normal(u0, v0)),
                ]))
            }
        }
        return polygons
    }

    static func tube(outerRadius: Float = 10, innerRadius: Float = 6, height: Float = 20, segments: Int = 32) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let halfHeight = height / 2
        func outer(_ angle: Float, _ y: Float) -> SIMD3<Float> {
            SIMD3(cos(angle) * outerRadius, y, sin(angle) * outerRadius)
        }
        func inner(_ angle: Float, _ y: Float) -> SIMD3<Float> {
            SIMD3(cos(angle) * innerRadius, y, sin(angle) * innerRadius)
        }
        for i in 0..<segments {
            let t0 = Float(i) / Float(segments) * 2 * .pi
            let t1 = Float(i + 1) / Float(segments) * 2 * .pi

            let no0 = simd_normalize(SIMD3<Float>(cos(t0), 0, sin(t0)))
            let no1 = simd_normalize(SIMD3<Float>(cos(t1), 0, sin(t1)))
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: outer(t0, halfHeight), normal: no0),
                CSGVertex(position: outer(t1, halfHeight), normal: no1),
                CSGVertex(position: outer(t1, -halfHeight), normal: no1),
                CSGVertex(position: outer(t0, -halfHeight), normal: no0),
            ]))

            let ni0 = -no0
            let ni1 = -no1
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: inner(t0, -halfHeight), normal: ni0),
                CSGVertex(position: inner(t1, -halfHeight), normal: ni1),
                CSGVertex(position: inner(t1, halfHeight), normal: ni1),
                CSGVertex(position: inner(t0, halfHeight), normal: ni0),
            ]))

            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: inner(t0, halfHeight), normal: SIMD3(0, 1, 0)),
                CSGVertex(position: inner(t1, halfHeight), normal: SIMD3(0, 1, 0)),
                CSGVertex(position: outer(t1, halfHeight), normal: SIMD3(0, 1, 0)),
                CSGVertex(position: outer(t0, halfHeight), normal: SIMD3(0, 1, 0)),
            ]))

            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: outer(t0, -halfHeight), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: outer(t1, -halfHeight), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: inner(t1, -halfHeight), normal: SIMD3(0, -1, 0)),
                CSGVertex(position: inner(t0, -halfHeight), normal: SIMD3(0, -1, 0)),
            ]))
        }
        return polygons
    }

    /// TinkerCAD-style "Roof": a rectangular base with a ridge line along Z, collapsing the
    /// top face into a single edge.
    static func roof(size: SIMD3<Float> = SIMD3(20, 16, 20)) -> [CSGPolygon] {
        let hw = size.x / 2, hh = size.y / 2, hd = size.z / 2
        let a = SIMD3<Float>(-hw, -hh, -hd)
        let b = SIMD3<Float>(hw, -hh, -hd)
        let c = SIMD3<Float>(hw, -hh, hd)
        let d = SIMD3<Float>(-hw, -hh, hd)
        let p = SIMD3<Float>(0, hh, -hd)
        let q = SIMD3<Float>(0, hh, hd)

        func flat(_ pts: [SIMD3<Float>]) -> CSGPolygon {
            let n = CSGMath.faceNormal(pts[0], pts[1], pts[2])
            return CSGPolygon(vertices: pts.map { CSGVertex(position: $0, normal: n) })
        }

        return [
            flat([a, b, c, d]),
            flat([b, a, p]),
            flat([d, c, q]),
            flat([a, d, q, p]),
            flat([p, q, c, b]),
        ]
    }

    /// TinkerCAD-style "Wedge": a box with the left edge (x = -hw) collapsed into a vertical
    /// ridge line, leaving a single sloped ramp face on the right — a right-triangular prism.
    /// Reuses `roof()`'s verified face-order pattern (bottom, one triangular end cap, the other
    /// end cap, one slope) minus its second slope, since the left slope has become a vertical wall.
    static func wedge(size: SIMD3<Float> = SIMD3(20, 20, 20)) -> [CSGPolygon] {
        let hw = size.x / 2, hh = size.y / 2, hd = size.z / 2
        let a = SIMD3<Float>(-hw, -hh, -hd)
        let b = SIMD3<Float>(hw, -hh, -hd)
        let c = SIMD3<Float>(hw, -hh, hd)
        let d = SIMD3<Float>(-hw, -hh, hd)
        let p = SIMD3<Float>(-hw, hh, -hd)
        let q = SIMD3<Float>(-hw, hh, hd)

        func flat(_ pts: [SIMD3<Float>]) -> CSGPolygon {
            let n = CSGMath.faceNormal(pts[0], pts[1], pts[2])
            return CSGPolygon(vertices: pts.map { CSGVertex(position: $0, normal: n) })
        }

        return [
            flat([a, b, c, d]), // bottom
            flat([a, d, q, p]), // vertical back wall (x = -hw)
            flat([p, q, c, b]), // sloped ramp face
            flat([b, a, p]),    // triangular end cap (z = -hd)
            flat([d, c, q]),    // triangular end cap (z = +hd)
        ]
    }

    /// Extrudes `text` into a manifold mesh lying flat on the ground plane (XZ), raised upward
    /// along Y — the same up-axis and origin-centered convention every other primitive here uses.
    /// Built via SceneKit's `SCNText` (glyph triangulation, including letters with holes like "O",
    /// is hard to hand-roll correctly).
    ///
    /// `SCNText`'s vertex/index buffers are built lazily by the renderer, not at construction —
    /// `sources`/`elements` read back empty until the geometry has gone through at least one
    /// renderer pass. `SCNRenderer.prepare` forces that off-screen before extraction, otherwise
    /// `toCSGPolygons()` silently returns nothing (verified empirically: 0 vertices before
    /// `prepare`, 164 after, for "Hi" at the defaults below).
    static func polygons(forText text: String, fontSize: Float = 12, depth: Float = 4) -> [CSGPolygon] {
        let trimmed = text.isEmpty ? " " : text
        let scnText = SCNText(string: trimmed, extrusionDepth: CGFloat(depth))
        scnText.font = UIFont.systemFont(ofSize: CGFloat(fontSize), weight: .bold)
        scnText.flatness = 0.2
        scnText.chamferRadius = 0

        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = SCNRenderer(device: device, options: nil)
            let prepScene = SCNScene()
            prepScene.rootNode.addChildNode(SCNNode(geometry: scnText))
            renderer.scene = prepScene
            renderer.prepare(prepScene, shouldAbortBlock: nil)
        }

        let raw = scnText.toCSGPolygons()
        guard !raw.isEmpty else { return [] }

        // SCNText builds glyphs in the XY plane, extruded along Z (already centered
        // front-to-back at z=0 with chamferRadius 0). Center X/Y on the glyph bounds, then
        // rotate -90° about X so that plane becomes XZ with the extrusion pointing up +Y. This
        // is a proper rotation (determinant +1), so vertex winding — and with it CSG plane
        // orientation — is preserved; no need to reverse vertex order the way a mirror would.
        var minP = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxP = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for polygon in raw {
            for v in polygon.vertices {
                minP = simd_min(minP, v.position)
                maxP = simd_max(maxP, v.position)
            }
        }
        let center = SIMD3<Float>((minP.x + maxP.x) / 2, (minP.y + maxP.y) / 2, 0)
        func rotated(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(p.x, p.z, -p.y) }

        return raw.map { polygon in
            CSGPolygon(vertices: polygon.vertices.map { v in
                CSGVertex(position: rotated(v.position - center), normal: simd_normalize(rotated(v.normal)))
            })
        }
    }

    static func star(points: Int = 5, innerRadius: Float = 5, outerRadius: Float = 12, height: Float = 8) -> [CSGPolygon] {
        var polygons: [CSGPolygon] = []
        let halfHeight = height / 2
        let count = points * 2
        func outline(_ i: Int) -> (Float, Float) {
            let angle = Float(i) / Float(count) * 2 * .pi
            let radius = i.isMultiple(of: 2) ? outerRadius : innerRadius
            return (cos(angle) * radius, sin(angle) * radius)
        }
        var top: [CSGVertex] = []
        var bottom: [CSGVertex] = []
        for i in 0..<count {
            let (x, z) = outline(i)
            top.append(CSGVertex(position: SIMD3(x, halfHeight, z), normal: SIMD3(0, 1, 0)))
            bottom.append(CSGVertex(position: SIMD3(x, -halfHeight, z), normal: SIMD3(0, -1, 0)))
        }
        polygons.append(CSGPolygon(vertices: top.reversed()))
        polygons.append(CSGPolygon(vertices: bottom))

        for i in 0..<count {
            let j = (i + 1) % count
            let (x0, z0) = outline(i)
            let (x1, z1) = outline(j)
            let a = SIMD3<Float>(x0, halfHeight, z0)
            let b = SIMD3<Float>(x1, halfHeight, z1)
            let c = SIMD3<Float>(x1, -halfHeight, z1)
            let d = SIMD3<Float>(x0, -halfHeight, z0)
            let normal = CSGMath.faceNormal(a, b, c)
            polygons.append(CSGPolygon(vertices: [
                CSGVertex(position: a, normal: normal),
                CSGVertex(position: b, normal: normal),
                CSGVertex(position: c, normal: normal),
                CSGVertex(position: d, normal: normal),
            ]))
        }
        return polygons
    }
}

enum CSGMath {
    static func faceNormal(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let n = simd_cross(b - a, c - a)
        let length = simd_length(n)
        return length > 1e-12 ? n / length : SIMD3(0, 0, 1)
    }
}
