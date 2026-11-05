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
struct ModelMetrics: Sendable {
    let triangleCount: Int
    /// Bounding box size in millimeters (width, depth, height — Z-up like a slicer shows it).
    let sizeMM: SIMD3<Float>
    /// True when the unit was guessed (meter-based scans/USDZ) rather than given by the format.
    let unitIsEstimated: Bool
    /// Enclosed volume in mm³ — only meaningful for closed meshes.
    let volumeMM3: Double
    let surfaceMM2: Double
    /// Edges used by only one triangle (holes in the mesh); nil when the mesh was too large to check.
    let openEdges: Int?

    var isWatertight: Bool? { openEdges.map { $0 == 0 } }

    static func measure(scene: SCNScene, format: ModelFormat) -> ModelMetrics {
        let triangles = MeshExtractor.triangles(in: scene)
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var volume: Double = 0
        var area: Double = 0
        for (a, b, c) in triangles {
            lower = simd_min(lower, simd_min(a, simd_min(b, c)))
            upper = simd_max(upper, simd_max(a, simd_max(b, c)))
            let da = SIMD3<Double>(a), db = SIMD3<Double>(b), dc = SIMD3<Double>(c)
            volume += simd_dot(da, simd_cross(db, dc)) / 6
            area += simd_length(simd_cross(db - da, dc - da)) / 2
        }
        var size = triangles.isEmpty ? .zero : upper - lower
        let scale = STLExporter.millimeterScale(format: format, largestExtent: size.max())
        size *= scale
        let s = Double(scale)
        // Loaded scenes are always Y-up; present them in the Z-up order slicers use.
        let ordered = SIMD3(size.x, size.z, size.y)
        return ModelMetrics(
            triangleCount: triangles.count,
            sizeMM: ordered,
            unitIsEstimated: !format.isZUpMillimeter,
            volumeMM3: abs(volume) * s * s * s,
            surfaceMM2: area * s * s,
            openEdges: triangles.count <= 1_500_000 ? countOpenEdges(triangles, extent: (upper - lower).max()) : nil
        )
    }

    /// Welds vertices on a fine grid (STL stores every triangle separately) and counts edges
    /// that only one triangle uses — each is a gap a slicer has to guess its way around.
    private static func countOpenEdges(_ triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)], extent: Float) -> Int {
        guard !triangles.isEmpty, extent > 0 else { return 0 }
        let cell = extent * 1e-5
        var vertexIDs: [SIMD3<Int32>: Int32] = [:]
        vertexIDs.reserveCapacity(triangles.count)
        func id(_ p: SIMD3<Float>) -> Int32 {
            let key = SIMD3<Int32>((p / cell).rounded(.toNearestOrAwayFromZero))
            if let existing = vertexIDs[key] { return existing }
            let new = Int32(vertexIDs.count)
            vertexIDs[key] = new
            return new
        }
        var edgeUses: [Int64: Int32] = [:]
        edgeUses.reserveCapacity(triangles.count * 3 / 2)
        func use(_ a: Int32, _ b: Int32) {
            guard a != b else { return }
            let key = Int64(min(a, b)) << 32 | Int64(max(a, b))
            edgeUses[key, default: 0] += 1
        }
        for (a, b, c) in triangles {
            let ia = id(a), ib = id(b), ic = id(c)
            use(ia, ib); use(ib, ic); use(ic, ia)
        }
        return edgeUses.values.reduce(0) { $0 + ($1 == 1 ? 1 : 0) }
    }
}

/// Filament/resin consumption estimate, using the material settings from the settings screen.
struct PrintEstimate {
    let grams: Double
    /// Meters of filament; nil for resin.
    let filamentMeters: Double?
    let cost: Double

    static func make(volumeMM3: Double, surfaceMM2: Double, settings: PrintSettings) -> PrintEstimate {
        let material = settings.material
        let usedMM3: Double
        if material.isResin {
            usedMM3 = volumeMM3
        } else {
            // Slicer-like approximation: solid perimeter/top/bottom shell plus sparse infill inside.
            let shell = min(volumeMM3, surfaceMM2 * settings.wallThickness)
            usedMM3 = shell + (volumeMM3 - shell) * settings.infill
        }
        let grams = usedMM3 / 1000 * material.density
        let radius = settings.filamentDiameter / 2
        let meters = material.isResin ? nil : usedMM3 / (.pi * radius * radius) / 1000
        return PrintEstimate(grams: grams, filamentMeters: meters, cost: grams / 1000 * settings.pricePerKilogram)
    }
}

enum FilamentMaterial: String, CaseIterable, Identifiable {
    case pla, petg, abs, asa, tpu, nylon, resin
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pla: "PLA"
        case .petg: "PETG"
        case .abs: "ABS"
        case .asa: "ASA"
        case .tpu: "TPU"
        case .nylon: "Nylon (PA)"
        case .resin: "Resin (SLA)"
        }
    }

    /// g/cm³
    var density: Double {
        switch self {
        case .pla: 1.24
        case .petg: 1.27
        case .abs: 1.04
        case .asa: 1.07
        case .tpu: 1.21
        case .nylon: 1.14
        case .resin: 1.12
        }
    }

    var isResin: Bool { self == .resin }
}

/// The print estimate settings, stored in UserDefaults (edited via `@AppStorage` in SettingsView).
struct PrintSettings {
    var material: FilamentMaterial
    /// 0…1
    var infill: Double
    /// mm
    var wallThickness: Double
    var filamentDiameter: Double
    var pricePerKilogram: Double

    enum Key {
        static let material = "printMaterial"
        static let infill = "printInfill"
        static let wall = "printWallThickness"
        static let diameter = "printFilamentDiameter"
        static let price = "printPricePerKg"
    }

    static let defaults: [String: Any] = [
        Key.material: FilamentMaterial.pla.rawValue,
        Key.infill: 15.0,
        Key.wall: 1.2,
        Key.diameter: 1.75,
        Key.price: 20.0,
    ]

    static var current: PrintSettings {
        let store = UserDefaults.standard
        store.register(defaults: defaults)
        return PrintSettings(
            material: FilamentMaterial(rawValue: store.string(forKey: Key.material) ?? "") ?? .pla,
            infill: store.double(forKey: Key.infill) / 100,
            wallThickness: store.double(forKey: Key.wall),
            filamentDiameter: store.double(forKey: Key.diameter),
            pricePerKilogram: store.double(forKey: Key.price)
        )
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case stl, obj
    var id: String { rawValue }
    var displayName: String { self == .stl ? "STL" : "OBJ" }
    var detail: String {
        self == .stl
            ? "Für jeden Slicer (Bambu Studio, PrusaSlicer, Cura, OrcaSlicer)"
            : "Für 3D-Programme wie Blender oder Fusion"
    }
}

/// Writes the library's export formats. Both are in millimeters, so a 1:1 export prints at
/// the size shown in the viewer.
enum MeshFileExporter {
    static func exportTemporary(scene: SCNScene, model: ModelFile, format: ExportFormat, scale: Float) throws -> URL {
        let triangles = MeshExtractor.triangles(in: scene)
        guard !triangles.isEmpty else { throw ModelLoaderError.emptyGeometry }
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (a, b, c) in triangles {
            lower = simd_min(lower, simd_min(a, simd_min(b, c)))
            upper = simd_max(upper, simd_max(a, simd_max(b, c)))
        }
        let mmScale = STLExporter.millimeterScale(format: model.format, largestExtent: (upper - lower).max()) * scale

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = model.displayName
        if abs(scale - 1) > 0.0001 { name += " (\(Int((scale * 100).rounded())) %)" }
        let url = folder.appendingPathComponent(name).appendingPathExtension(format.rawValue)
        switch format {
        case .stl: try STLExporter.write(triangles: triangles, millimeterScale: mmScale, to: url)
        case .obj: try OBJExporter.write(triangles: triangles, millimeterScale: mmScale, name: model.displayName, to: url)
        }
        return url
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
        try write(triangles: triangles, sourceIsZUp: sourceIsZUp, millimeterScale: millimeterScale, to: url)
    }

    static func write(
        triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)],
        sourceIsZUp: Bool = false,
        millimeterScale: Float,
        to url: URL
    ) throws {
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

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func appendFloat(_ value: Float, to data: inout Data) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
}

/// Wavefront OBJ with shared (welded) vertices. OBJ is conventionally Y-up, which matches
/// the loaded scenes, so no axis swap is needed.
enum OBJExporter {
    static func write(
        triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)],
        millimeterScale: Float,
        name: String,
        to url: URL
    ) throws {
        var indices: [SIMD3<Float>: Int] = [:]
        var vertexLines = ""
        var faceLines = ""
        func index(_ p: SIMD3<Float>) -> Int {
            let v = p * millimeterScale
            if let existing = indices[v] { return existing }
            let new = indices.count + 1
            indices[v] = new
            vertexLines += "v \(v.x) \(v.y) \(v.z)\n"
            return new
        }
        for (a, b, c) in triangles {
            let ia = index(a), ib = index(b), ic = index(c)
            faceLines += "f \(ia) \(ib) \(ic)\n"
        }
        let text = "# ModelVault OBJ export (Millimeter)\no \(name)\n" + vertexLines + faceLines
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}
