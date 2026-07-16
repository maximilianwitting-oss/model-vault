import Foundation
import SceneKit
import UIKit

/// Parses both binary and ASCII STL — a format Model I/O/SceneKit has no native support for.
enum STLParser {
    static func parseGeometry(url: URL) throws -> SCNGeometry {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if let geometry = try? parseBinary(data: data) {
            return geometry
        }
        return try parseASCII(data: data)
    }

    private static func parseBinary(data: Data) throws -> SCNGeometry {
        guard data.count >= 84 else { throw ModelLoaderError.parsingFailed("STL-Datei zu kurz") }

        let triangleCount: UInt32 = data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 80, as: UInt32.self)
        }
        // Binary STL is fully determined by its header count; if the byte count doesn't
        // match exactly this is almost certainly an ASCII file (which may also start with "solid").
        let expectedSize = 84 + Int(triangleCount) * 50
        guard triangleCount > 0, data.count == expectedSize else {
            throw ModelLoaderError.parsingFailed("Keine binäre STL-Datei")
        }

        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        vertices.reserveCapacity(Int(triangleCount) * 3)
        normals.reserveCapacity(Int(triangleCount) * 3)

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 84
            for _ in 0..<triangleCount {
                let normal = SCNVector3(
                    raw.loadUnaligned(fromByteOffset: offset, as: Float32.self),
                    raw.loadUnaligned(fromByteOffset: offset + 4, as: Float32.self),
                    raw.loadUnaligned(fromByteOffset: offset + 8, as: Float32.self)
                )
                offset += 12
                for _ in 0..<3 {
                    let vertex = SCNVector3(
                        raw.loadUnaligned(fromByteOffset: offset, as: Float32.self),
                        raw.loadUnaligned(fromByteOffset: offset + 4, as: Float32.self),
                        raw.loadUnaligned(fromByteOffset: offset + 8, as: Float32.self)
                    )
                    vertices.append(vertex)
                    normals.append(normal)
                    offset += 12
                }
                offset += 2 // attribute byte count, unused
            }
        }

        return makeGeometry(vertices: vertices, normals: normals)
    }

    private static func parseASCII(data: Data) throws -> SCNGeometry {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ModelLoaderError.parsingFailed("Unbekannte Textkodierung")
        }

        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var currentNormal = SCNVector3(0, 0, 1)

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("facet normal") {
                let parts = line.split(separator: " ").compactMap { Float($0) }
                if parts.count == 3 {
                    currentNormal = SCNVector3(parts[0], parts[1], parts[2])
                }
            } else if line.hasPrefix("vertex") {
                let parts = line.split(separator: " ").dropFirst().compactMap { Float($0) }
                if parts.count == 3 {
                    vertices.append(SCNVector3(parts[0], parts[1], parts[2]))
                    normals.append(currentNormal)
                }
            }
        }

        guard !vertices.isEmpty else {
            throw ModelLoaderError.parsingFailed("Keine Dreiecke in der STL-Datei gefunden")
        }
        return makeGeometry(vertices: vertices, normals: normals)
    }

    private static func makeGeometry(vertices: [SCNVector3], normals: [SCNVector3]) -> SCNGeometry {
        // STL files frequently store degenerate (0,0,0) or otherwise unreliable per-facet
        // normals; recompute from vertex winding whenever the stored normal isn't usable so
        // lighting never silently renders a model pitch black.
        var resolvedNormals = normals
        var index = 0
        while index + 2 < vertices.count {
            if normals[index].length() < 0.5 {
                let edge1 = vertices[index + 1] - vertices[index]
                let edge2 = vertices[index + 2] - vertices[index]
                let faceNormal = edge1.cross(edge2).normalized()
                resolvedNormals[index] = faceNormal
                resolvedNormals[index + 1] = faceNormal
                resolvedNormals[index + 2] = faceNormal
            }
            index += 3
        }

        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: resolvedNormals)
        let indices = Array(Int32(0)..<Int32(vertices.count))
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)

        let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(white: 0.75, alpha: 1)
        material.lightingModel = .lambert
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }
}

extension SCNVector3 {
    static func - (lhs: SCNVector3, rhs: SCNVector3) -> SCNVector3 {
        SCNVector3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z)
    }

    func length() -> Float {
        (x * x + y * y + z * z).squareRoot()
    }

    func cross(_ other: SCNVector3) -> SCNVector3 {
        SCNVector3(
            y * other.z - z * other.y,
            z * other.x - x * other.z,
            x * other.y - y * other.x
        )
    }

    func normalized() -> SCNVector3 {
        let len = length()
        guard len > 0 else { return SCNVector3(0, 0, 1) }
        return SCNVector3(x / len, y / len, z / len)
    }
}
