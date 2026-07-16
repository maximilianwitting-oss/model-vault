import SceneKit
import UIKit
import simd

/// Bridges the format-agnostic CSG engine to SceneKit, in both directions: pulling a triangle
/// soup out of ANY SCNGeometry (however it was produced — Model I/O, our own STL/3MF parsers,
/// or a previous CSG result) so existing library models can become CSG editor input, and turning
/// a CSG boolean result back into a renderable/exportable SCNGeometry.
extension SCNGeometry {
    func toCSGPolygons() -> [CSGPolygon] {
        guard let positionSource = sources(for: .vertex).first else { return [] }
        let positions = positionSource.readVectors()
        let normals = sources(for: .normal).first?.readVectors()

        var polygons: [CSGPolygon] = []
        for element in elements where element.primitiveType == .triangles {
            let indices = element.readIndices()
            var i = 0
            while i + 2 < indices.count {
                defer { i += 3 }
                let ia = indices[i], ib = indices[i + 1], ic = indices[i + 2]
                guard ia < positions.count, ib < positions.count, ic < positions.count else { continue }
                let pa = positions[ia], pb = positions[ib], pc = positions[ic]
                let faceNormal = CSGSceneKitBridge.faceNormal(pa, pb, pc)
                let na = normals?[safe: ia] ?? faceNormal
                let nb = normals?[safe: ib] ?? faceNormal
                let nc = normals?[safe: ic] ?? faceNormal
                polygons.append(CSGPolygon(vertices: [
                    CSGVertex(position: pa, normal: na),
                    CSGVertex(position: pb, normal: nb),
                    CSGVertex(position: pc, normal: nc),
                ]))
            }
        }
        return polygons
    }
}

extension Array where Element == CSGPolygon {
    func toSCNGeometry(color: UIColor = UIColor(white: 0.8, alpha: 1)) -> SCNGeometry {
        var positions: [SCNVector3] = []
        var normals: [SCNVector3] = []
        for polygon in self {
            for (a, b, c) in polygon.triangles {
                positions.append(contentsOf: [SCNVector3(a.position), SCNVector3(b.position), SCNVector3(c.position)])
                normals.append(contentsOf: [SCNVector3(a.normal), SCNVector3(b.normal), SCNVector3(c.normal)])
            }
        }

        let vertexSource = SCNGeometrySource(vertices: positions)
        let normalSource = SCNGeometrySource(normals: normals)
        let indices = [Int32](Int32(0)..<Int32(positions.count))
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)

        let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .lambert
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }
}

private enum CSGSceneKitBridge {
    static func faceNormal(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let n = simd_cross(b - a, c - a)
        let length = simd_length(n)
        return length > 1e-12 ? n / length : SIMD3(0, 0, 1)
    }
}

private extension SCNGeometrySource {
    func readVectors() -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(vectorCount)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<vectorCount {
                let base = dataOffset + i * dataStride
                func component(_ c: Int) -> Float {
                    let offset = base + c * bytesPerComponent
                    if bytesPerComponent >= 8 {
                        return Float(raw.loadUnaligned(fromByteOffset: offset, as: Double.self))
                    }
                    return raw.loadUnaligned(fromByteOffset: offset, as: Float32.self)
                }
                let x = component(0)
                let y = componentsPerVector > 1 ? component(1) : 0
                let z = componentsPerVector > 2 ? component(2) : 0
                result.append(SIMD3<Float>(x, y, z))
            }
        }
        return result
    }
}

private extension SCNGeometryElement {
    func readIndices() -> [Int] {
        var result: [Int] = []
        let count = primitiveCount * 3
        result.reserveCapacity(count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let offset = i * bytesPerIndex
                let value: Int
                switch bytesPerIndex {
                case 1: value = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt8.self))
                case 2: value = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                default: value = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                }
                result.append(value)
            }
        }
        return result
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
