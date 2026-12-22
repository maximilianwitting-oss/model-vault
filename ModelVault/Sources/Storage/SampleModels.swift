import Foundation
import simd

/// Three small printable models, generated on demand, so a new library can be tried out
/// without hunting for files first.
enum SampleModels {
    private typealias Triangle = (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)

    /// Writes the samples as STL files (Z-up, millimeters) into a temporary folder.
    static func write() throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Beispiele-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try [("Spiralvase", vase()), ("Kabelhalter", cableHolder()), ("Griffring", ring())].map { name, triangles in
            let url = folder.appendingPathComponent(name).appendingPathExtension("stl")
            try binarySTL(triangles).write(to: url)
            return url
        }
    }

    /// Revolves a closed profile (radius, height) around Z. `shape` bends the radius by angle and height.
    private static func revolve(_ profile: [(r: Float, z: Float)], segments: Int,
                                shape: (Float, Float) -> Float = { _, _ in 1 }) -> [Triangle] {
        surface(segments, profile.count) { i, j in
            let angle = 2 * Float.pi * Float(i) / Float(segments)
            let (r, z) = profile[j]
            let radius = r * shape(angle, z)
            return SIMD3(radius * cos(angle), radius * sin(angle), z)
        }
    }

    /// Triangulates a surface that closes on itself in both directions.
    private static func surface(_ u: Int, _ v: Int, _ point: (Int, Int) -> SIMD3<Float>) -> [Triangle] {
        var result: [Triangle] = []
        for i in 0..<u {
            for j in 0..<v {
                let a = point(i, j), b = point((i + 1) % u, j)
                let c = point((i + 1) % u, (j + 1) % v), d = point(i, (j + 1) % v)
                if a != b, b != c, a != c { result.append((a, b, c)) }
                if a != c, c != d, a != d { result.append((a, c, d)) }
            }
        }
        return result
    }

    private static func vase() -> [Triangle] {
        let heights = (0...40).map { Float($0) * 2.5 }
        func radius(_ z: Float) -> Float { 27 + 9 * sin(z / 22) }
        let outer = heights.map { (r: radius($0), z: $0) }
        let inner = heights.reversed().filter { $0 > 2 }.map { (r: radius($0) - 2, z: $0) }
        return revolve([(0, 0)] + outer + inner + [(0, 2.5)], segments: 120) { angle, z in
            1 + 0.12 * cos(6 * (angle + 0.012 * z))
        }
    }

    private static func ring() -> [Triangle] {
        surface(120, 32) { i, j in
            let u = 2 * Float.pi * Float(i) / 120, v = 2 * Float.pi * Float(j) / 32
            let tube = 7 * (1 + 0.22 * sin(8 * u))
            return SIMD3((30 + tube * cos(v)) * cos(u), (30 + tube * cos(v)) * sin(u), tube * sin(v) + 8.6)
        }
    }

    /// A U-shaped clip, extruded along Y.
    private static func cableHolder() -> [Triangle] {
        let outline: [SIMD2<Float>] = [[0, 0], [60, 0], [60, 25], [55, 25], [55, 4], [5, 4], [5, 25], [0, 25]]
        let caps = [(0, 1, 4), (0, 4, 5), (1, 2, 3), (1, 3, 4), (0, 5, 6), (0, 6, 7)]
        func point(_ i: Int, _ y: Float) -> SIMD3<Float> { SIMD3(outline[i].x, y, outline[i].y) }
        var result: [Triangle] = []
        for (a, b, c) in caps {
            result.append((point(a, 0), point(b, 0), point(c, 0)))
            result.append((point(a, 30), point(c, 30), point(b, 30)))
        }
        for i in outline.indices {
            let next = (i + 1) % outline.count
            result.append((point(i, 0), point(next, 30), point(next, 0)))
            result.append((point(i, 0), point(i, 30), point(next, 30)))
        }
        return result
    }

    private static func binarySTL(_ triangles: [Triangle]) -> Data {
        var data = Data(count: 80)
        withUnsafeBytes(of: UInt32(triangles.count).littleEndian) { data.append(contentsOf: $0) }
        for (a, b, c) in triangles {
            let cross = simd_cross(b - a, c - a)
            let normal = simd_length(cross) > 0 ? simd_normalize(cross) : .zero
            for vector in [normal, a, b, c] {
                for value in [vector.x, vector.y, vector.z] {
                    withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
                }
            }
            data.append(contentsOf: [0, 0])
        }
        return data
    }
}
