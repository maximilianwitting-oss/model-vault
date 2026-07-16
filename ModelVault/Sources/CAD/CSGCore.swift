import simd

/// A classic BSP-tree mesh boolean engine (the well-known "csg.js" algorithm by Evan Wallace,
/// ported to Swift/simd). No Apple framework provides mesh CSG, so this implements it directly:
/// each solid is a set of convex polygons; booleans work by partitioning one solid's polygons
/// with the other's BSP tree, keeping/discarding/splitting pieces, then recombining.

struct CSGVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>

    func flipped() -> CSGVertex {
        CSGVertex(position: position, normal: -normal)
    }

    static func interpolate(_ a: CSGVertex, _ b: CSGVertex, _ t: Float) -> CSGVertex {
        let position = a.position + (b.position - a.position) * t
        let blended = a.normal + (b.normal - a.normal) * t
        let normal = simd_length(blended) > 1e-8 ? simd_normalize(blended) : a.normal
        return CSGVertex(position: position, normal: normal)
    }
}

struct CSGPlane {
    var normal: SIMD3<Float>
    var w: Float

    static let epsilon: Float = 1e-5

    init(normal: SIMD3<Float>, w: Float) {
        self.normal = normal
        self.w = w
    }

    /// Newell's method — sums a cross product contribution across every edge rather than
    /// trusting just the first three points, so it stays correct for non-convex (e.g.
    /// star-shaped) planar polygons where an early vertex can be a reflex/concave point.
    init?(points: [SIMD3<Float>]) {
        guard points.count >= 3 else { return nil }
        var n = SIMD3<Float>(0, 0, 0)
        for i in 0..<points.count {
            let current = points[i]
            let next = points[(i + 1) % points.count]
            n.x += (current.y - next.y) * (current.z + next.z)
            n.y += (current.z - next.z) * (current.x + next.x)
            n.z += (current.x - next.x) * (current.y + next.y)
        }
        let length = simd_length(n)
        guard length > 1e-12 else { return nil }
        let normalized = n / length
        self.normal = normalized
        self.w = simd_dot(normalized, points[0])
    }

    func flipped() -> CSGPlane {
        CSGPlane(normal: -normal, w: -w)
    }

    /// Splits `polygon` against this plane, appending the resulting pieces into the given lists.
    /// `coplanarFront`/`coplanarBack` and `front`/`back` may be the very same arrays (as in
    /// `CSGNode.clipPolygons`) — that's intentional and matches the reference algorithm.
    func splitPolygon(
        _ polygon: CSGPolygon,
        coplanarFront: inout [CSGPolygon],
        coplanarBack: inout [CSGPolygon],
        front: inout [CSGPolygon],
        back: inout [CSGPolygon]
    ) {
        let COPLANAR = 0, FRONT = 1, BACK = 2, SPANNING = 3
        var polygonType = 0
        var types: [Int] = []
        types.reserveCapacity(polygon.vertices.count)

        for v in polygon.vertices {
            let t = simd_dot(normal, v.position) - w
            let type = t < -Self.epsilon ? BACK : (t > Self.epsilon ? FRONT : COPLANAR)
            polygonType |= type
            types.append(type)
        }

        switch polygonType {
        case COPLANAR:
            if simd_dot(normal, polygon.plane.normal) > 0 {
                coplanarFront.append(polygon)
            } else {
                coplanarBack.append(polygon)
            }
        case FRONT:
            front.append(polygon)
        case BACK:
            back.append(polygon)
        default:
            var f: [CSGVertex] = []
            var b: [CSGVertex] = []
            let count = polygon.vertices.count
            for i in 0..<count {
                let j = (i + 1) % count
                let ti = types[i]
                let tj = types[j]
                let vi = polygon.vertices[i]
                let vj = polygon.vertices[j]
                if ti != BACK { f.append(vi) }
                if ti != FRONT { b.append(vi) }
                if (ti | tj) == SPANNING {
                    let denom = simd_dot(normal, vj.position - vi.position)
                    guard abs(denom) > 1e-12 else { continue }
                    let t = (w - simd_dot(normal, vi.position)) / denom
                    let vNew = CSGVertex.interpolate(vi, vj, t)
                    f.append(vNew)
                    b.append(vNew)
                }
            }
            if f.count >= 3 { front.append(CSGPolygon(vertices: f)) }
            if b.count >= 3 { back.append(CSGPolygon(vertices: b)) }
        }
    }
}

struct CSGPolygon {
    var vertices: [CSGVertex]
    var plane: CSGPlane

    init(vertices: [CSGVertex]) {
        self.vertices = vertices
        self.plane = CSGPlane(points: vertices.map(\.position)) ?? CSGPlane(normal: SIMD3(0, 0, 1), w: 0)
    }

    func flipped() -> CSGPolygon {
        CSGPolygon(vertices: vertices.reversed().map { $0.flipped() })
    }

    /// Fan triangulation — polygons can have more than 3 vertices after repeated clipping.
    var triangles: [(CSGVertex, CSGVertex, CSGVertex)] {
        guard vertices.count >= 3 else { return [] }
        var result: [(CSGVertex, CSGVertex, CSGVertex)] = []
        for i in 1..<(vertices.count - 1) {
            result.append((vertices[0], vertices[i], vertices[i + 1]))
        }
        return result
    }
}

final class CSGNode {
    private var plane: CSGPlane?
    private var front: CSGNode?
    private var back: CSGNode?
    private var polygons: [CSGPolygon] = []

    convenience init(_ polygons: [CSGPolygon]) {
        self.init()
        build(polygons)
    }

    init() {}

    func invert() {
        for i in polygons.indices {
            polygons[i] = polygons[i].flipped()
        }
        plane = plane?.flipped()
        front?.invert()
        back?.invert()
        swap(&front, &back)
    }

    func clipPolygons(_ polygons: [CSGPolygon]) -> [CSGPolygon] {
        guard let plane else { return polygons }
        var front: [CSGPolygon] = []
        var back: [CSGPolygon] = []
        for polygon in polygons {
            var coplanarFront: [CSGPolygon] = []
            var coplanarBack: [CSGPolygon] = []
            plane.splitPolygon(polygon, coplanarFront: &coplanarFront, coplanarBack: &coplanarBack, front: &front, back: &back)
            front.append(contentsOf: coplanarFront)
            back.append(contentsOf: coplanarBack)
        }
        if let frontNode = self.front {
            front = frontNode.clipPolygons(front)
        }
        if let backNode = self.back {
            back = backNode.clipPolygons(back)
        } else {
            back = []
        }
        return front + back
    }

    func clipTo(_ bsp: CSGNode) {
        polygons = bsp.clipPolygons(polygons)
        front?.clipTo(bsp)
        back?.clipTo(bsp)
    }

    func allPolygons() -> [CSGPolygon] {
        var result = polygons
        if let front { result += front.allPolygons() }
        if let back { result += back.allPolygons() }
        return result
    }

    func build(_ polygons: [CSGPolygon]) {
        guard !polygons.isEmpty else { return }
        if plane == nil {
            plane = polygons[0].plane
        }
        guard let plane else { return }

        var coplanarFront: [CSGPolygon] = []
        var coplanarBack: [CSGPolygon] = []
        var frontList: [CSGPolygon] = []
        var backList: [CSGPolygon] = []

        for polygon in polygons {
            plane.splitPolygon(polygon, coplanarFront: &coplanarFront, coplanarBack: &coplanarBack, front: &frontList, back: &backList)
        }
        self.polygons.append(contentsOf: coplanarFront)
        self.polygons.append(contentsOf: coplanarBack)

        if !frontList.isEmpty {
            let node = front ?? CSGNode()
            node.build(frontList)
            front = node
        }
        if !backList.isEmpty {
            let node = back ?? CSGNode()
            node.build(backList)
            back = node
        }
    }
}

enum CSG {
    static func union(_ a: [CSGPolygon], _ b: [CSGPolygon]) -> [CSGPolygon] {
        let nodeA = CSGNode(a)
        let nodeB = CSGNode(b)
        nodeA.clipTo(nodeB)
        nodeB.clipTo(nodeA)
        nodeB.invert()
        nodeB.clipTo(nodeA)
        nodeB.invert()
        nodeA.build(nodeB.allPolygons())
        return nodeA.allPolygons()
    }

    static func subtract(_ a: [CSGPolygon], _ b: [CSGPolygon]) -> [CSGPolygon] {
        let nodeA = CSGNode(a)
        let nodeB = CSGNode(b)
        nodeA.invert()
        nodeA.clipTo(nodeB)
        nodeB.clipTo(nodeA)
        nodeB.invert()
        nodeB.clipTo(nodeA)
        nodeB.invert()
        nodeA.build(nodeB.allPolygons())
        nodeA.invert()
        return nodeA.allPolygons()
    }

    static func intersect(_ a: [CSGPolygon], _ b: [CSGPolygon]) -> [CSGPolygon] {
        let nodeA = CSGNode(a)
        let nodeB = CSGNode(b)
        nodeA.invert()
        nodeB.clipTo(nodeA)
        nodeB.invert()
        nodeA.clipTo(nodeB)
        nodeB.clipTo(nodeA)
        nodeA.build(nodeB.allPolygons())
        nodeA.invert()
        return nodeA.allPolygons()
    }
}
