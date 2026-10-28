import Foundation
import SceneKit
import simd

/// Flattens every geometry in a scene into world-space triangles, regardless of how the
/// loader stored it (STL triangle soup, indexed Model I/O meshes, strips or OBJ polygons).
enum MeshExtractor {
    static func triangles(in scene: SCNScene) -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        var result: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry,
                  let source = geometry.sources(for: .vertex).first else { return }
            let transform = node.simdWorldTransform
            let positions = readPositions(source).map { p -> SIMD3<Float> in
                let w = transform * SIMD4<Float>(p, 1)
                return SIMD3(w.x, w.y, w.z)
            }
            for element in geometry.elements {
                appendTriangles(of: element, positions: positions, to: &result)
            }
        }
        return result
    }

    private static func readPositions(_ source: SCNGeometrySource) -> [SIMD3<Float>] {
        let count = source.vectorCount
        let stride = source.dataStride
        let offset = source.dataOffset
        let componentSize = source.bytesPerComponent
        guard source.usesFloatComponents, source.componentsPerVector >= 3 else { return [] }

        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(count)
        source.data.withUnsafeBytes { raw in
            for i in 0..<count {
                let base = i * stride + offset
                guard base + componentSize * 3 <= raw.count else { break }
                if componentSize == 8 {
                    positions.append(SIMD3(
                        Float(raw.loadUnaligned(fromByteOffset: base, as: Double.self)),
                        Float(raw.loadUnaligned(fromByteOffset: base + 8, as: Double.self)),
                        Float(raw.loadUnaligned(fromByteOffset: base + 16, as: Double.self))
                    ))
                } else {
                    positions.append(SIMD3(
                        raw.loadUnaligned(fromByteOffset: base, as: Float.self),
                        raw.loadUnaligned(fromByteOffset: base + 4, as: Float.self),
                        raw.loadUnaligned(fromByteOffset: base + 8, as: Float.self)
                    ))
                }
            }
        }
        return positions
    }

    private static func appendTriangles(
        of element: SCNGeometryElement,
        positions: [SIMD3<Float>],
        to result: inout [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]
    ) {
        let indexSize = element.bytesPerIndex
        let data = element.data
        let indexCount = data.count / max(indexSize, 1)

        func index(_ i: Int) -> Int {
            data.withUnsafeBytes { raw in
                switch indexSize {
                case 1: Int(raw.load(fromByteOffset: i, as: UInt8.self))
                case 2: Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                default: Int(raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                }
            }
        }
        func add(_ a: Int, _ b: Int, _ c: Int) {
            guard a < positions.count, b < positions.count, c < positions.count else { return }
            result.append((positions[a], positions[b], positions[c]))
        }

        switch element.primitiveType {
        case .triangles:
            let count = min(element.primitiveCount * 3, indexCount) / 3
            for t in 0..<count {
                add(index(t * 3), index(t * 3 + 1), index(t * 3 + 2))
            }
        case .triangleStrip:
            guard indexCount >= 3 else { return }
            for t in 0..<(indexCount - 2) {
                if t % 2 == 0 { add(index(t), index(t + 1), index(t + 2)) } else { add(index(t + 1), index(t), index(t + 2)) }
            }
        case .polygon:
            // Layout: `primitiveCount` vertex counts, followed by the concatenated indices.
            let polygonCount = element.primitiveCount
            var cursor = polygonCount
            for p in 0..<polygonCount where p < indexCount {
                let sides = index(p)
                guard sides >= 3, cursor + sides <= indexCount else { cursor += sides; continue }
                let first = index(cursor)
                for k in 1..<(sides - 1) {
                    add(first, index(cursor + k), index(cursor + k + 1))
                }
                cursor += sides
            }
        default:
            break
        }
    }
}

/// Measurements shown in the viewer's info panel.
struct ModelMetrics {
    let triangleCount: Int
    /// Bounding box size in millimeters (width, depth, height — Z-up like a slicer shows it).
    let sizeMM: SIMD3<Float>
    /// True when the unit was guessed (meter-based scans/USDZ) rather than given by the format.
    let unitIsEstimated: Bool

    static func measure(scene: SCNScene, format: ModelFormat) -> ModelMetrics {
        let triangles = MeshExtractor.triangles(in: scene)
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (a, b, c) in triangles {
            lower = simd_min(lower, simd_min(a, simd_min(b, c)))
            upper = simd_max(upper, simd_max(a, simd_max(b, c)))
        }
        var size = triangles.isEmpty ? .zero : upper - lower
        let scale = STLExporter.millimeterScale(format: format, largestExtent: size.max())
        size *= scale
        // Loaded scenes are always Y-up; present them in the Z-up order slicers use.
        let ordered = SIMD3(size.x, size.z, size.y)
        return ModelMetrics(triangleCount: triangles.count, sizeMM: ordered, unitIsEstimated: !format.isZUpMillimeter)
    }
}

/// Writes binary STL — the format every slicer (Bambu Studio, PrusaSlicer, Cura) accepts,
/// so any library model, scan or CAD design can go straight to the 3D printer.
enum STLExporter {
    /// Y-up scenes (everything ModelLoader and the CAD editor produce) are rotated to Z-up so
    /// they stand upright on the slicer's build plate.
    static func write(scene: SCNScene, sourceIsZUp: Bool = false, millimeterScale: Float, to url: URL) throws {
        let triangles = MeshExtractor.triangles(in: scene)
        guard !triangles.isEmpty else { throw ModelLoaderError.emptyGeometry }

        func convert(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let v = sourceIsZUp ? p : SIMD3(p.x, -p.z, p.y)
            return v * millimeterScale
        }

        var data = Data(capacity: 84 + triangles.count * 50)
        var header = Data("ModelVault STL export".utf8)
        header.append(Data(count: 80 - header.count))
        data.append(header)
        appendUInt32(UInt32(triangles.count), to: &data)

        for (a0, b0, c0) in triangles {
            let a = convert(a0), b = convert(b0), c = convert(c0)
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            let normal = length > 1e-12 ? cross / length : SIMD3<Float>(0, 0, 1)
            for v in [normal, a, b, c] {
                appendFloat(v.x, to: &data)
                appendFloat(v.y, to: &data)
                appendFloat(v.z, to: &data)
            }
            data.append(contentsOf: [0, 0])
        }
        try data.write(to: url, options: .atomic)
    }

    /// STL/3MF are already millimeters. Model I/O formats carry no reliable unit: tiny
    /// extents almost certainly mean meters (LiDAR scans, AR assets), so those are scaled up.
    static func millimeterScale(format: ModelFormat, largestExtent: Float) -> Float {
        if format.isZUpMillimeter { return 1 }
        return largestExtent > 0 && largestExtent < 5 ? 1000 : 1
    }

    /// Exports a library model as STL into a temporary file ready for the share sheet.
    static func exportTemporary(scene: SCNScene, model: ModelFile) throws -> URL {
        let triangles = MeshExtractor.triangles(in: scene)
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (a, b, c) in triangles {
            lower = simd_min(lower, simd_min(a, simd_min(b, c)))
            upper = simd_max(upper, simd_max(a, simd_max(b, c)))
        }
        let extent = triangles.isEmpty ? 0 : (upper - lower).max()

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(model.displayName).appendingPathExtension("stl")
        try write(
            scene: scene,
            millimeterScale: millimeterScale(format: model.format, largestExtent: extent),
            to: url
        )
        return url
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func appendFloat(_ value: Float, to data: inout Data) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
}
