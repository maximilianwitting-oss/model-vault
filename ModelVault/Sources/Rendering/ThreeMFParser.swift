import Foundation
import SceneKit
import simd
import UIKit

struct ThreeMFObject {
    var vertices: [SCNVector3] = []
    var triangleIndices: [Int32] = []
}

struct ThreeMFBuildItem {
    let objectID: String
    let transform: simd_float4x4?
}

/// Parses the geometry (vertices + triangles + build-item transforms) out of a .3mf's
/// `3D/3dmodel.model` XML entry. Materials/colors are intentionally out of scope for v1.
enum ThreeMFParser {
    static func parseNode(url: URL) throws -> SCNNode {
        let zipData = try Data(contentsOf: url, options: .mappedIfSafe)
        let archive = try ZipArchive(data: zipData)

        guard let entryName = archive.entries.first(where: { $0.name.hasSuffix("3dmodel.model") })?.name else {
            throw ModelLoaderError.parsingFailed("Kein 3D-Modell im 3MF-Container gefunden")
        }

        let xmlData = try archive.data(for: entryName)
        let delegate = ThreeMFXMLDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ModelLoaderError.parsingFailed("3MF-XML konnte nicht gelesen werden")
        }

        let items: [ThreeMFBuildItem] = delegate.buildItems.isEmpty
            ? delegate.objects.keys.map { ThreeMFBuildItem(objectID: $0, transform: nil) }
            : delegate.buildItems

        let rootNode = SCNNode()
        for item in items {
            guard let object = delegate.objects[item.objectID], !object.vertices.isEmpty else { continue }
            let node = SCNNode(geometry: makeGeometry(object: object))
            if let transform = item.transform {
                node.simdTransform = transform
            }
            rootNode.addChildNode(node)
        }

        guard !rootNode.childNodes.isEmpty else { throw ModelLoaderError.emptyGeometry }
        return rootNode
    }

    private static func makeGeometry(object: ThreeMFObject) -> SCNGeometry {
        // Flatten to a triangle soup with per-face normals (like STLParser) — simple,
        // always-correct flat shading that doesn't depend on vertex winding consistency.
        var flatVertices: [SCNVector3] = []
        var flatNormals: [SCNVector3] = []
        flatVertices.reserveCapacity(object.triangleIndices.count)
        flatNormals.reserveCapacity(object.triangleIndices.count)

        var i = 0
        while i + 2 < object.triangleIndices.count {
            let indices = (object.triangleIndices[i], object.triangleIndices[i + 1], object.triangleIndices[i + 2])
            guard let a = object.vertices[safe: Int(indices.0)],
                  let b = object.vertices[safe: Int(indices.1)],
                  let c = object.vertices[safe: Int(indices.2)] else {
                i += 3
                continue
            }
            let faceNormal = (b - a).cross(c - a).normalized()
            flatVertices.append(contentsOf: [a, b, c])
            flatNormals.append(contentsOf: [faceNormal, faceNormal, faceNormal])
            i += 3
        }

        let vertexSource = SCNGeometrySource(vertices: flatVertices)
        let normalSource = SCNGeometrySource(normals: flatNormals)
        let indices = Array(Int32(0)..<Int32(flatVertices.count))
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)

        let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(white: 0.8, alpha: 1)
        material.lightingModel = .lambert
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private final class ThreeMFXMLDelegate: NSObject, XMLParserDelegate {
    var objects: [String: ThreeMFObject] = [:]
    var buildItems: [ThreeMFBuildItem] = []

    private var currentObjectID: String?
    private var currentObject = ThreeMFObject()

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        // Some 3MF producers write elements with a namespace prefix (e.g. "m:object")
        // instead of relying on the default namespace — strip it so both forms match.
        let elementName = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch elementName {
        case "object":
            if let id = attributeDict["id"] {
                currentObjectID = id
                currentObject = ThreeMFObject()
            }
        case "vertex":
            guard let x = Float(attributeDict["x"] ?? ""),
                  let y = Float(attributeDict["y"] ?? ""),
                  let z = Float(attributeDict["z"] ?? "") else { return }
            currentObject.vertices.append(SCNVector3(x, y, z))
        case "triangle":
            guard let v1 = Int32(attributeDict["v1"] ?? ""),
                  let v2 = Int32(attributeDict["v2"] ?? ""),
                  let v3 = Int32(attributeDict["v3"] ?? "") else { return }
            currentObject.triangleIndices.append(contentsOf: [v1, v2, v3])
        case "item":
            guard let objectID = attributeDict["objectid"] else { return }
            let transform = attributeDict["transform"].flatMap(ThreeMFXMLDelegate.parseTransform)
            buildItems.append(ThreeMFBuildItem(objectID: objectID, transform: transform))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let elementName = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if elementName == "object", let id = currentObjectID {
            objects[id] = currentObject
            currentObjectID = nil
        }
    }

    /// 3MF transform strings are 12 space-separated numbers forming a row-vector matrix:
    /// rows (m00 m01 m02)(m10 m11 m12)(m20 m21 m22)(m30 m31 m32=translation), applied as p' = p * M.
    private static func parseTransform(_ string: String) -> simd_float4x4? {
        let values = string.split(separator: " ").compactMap { Float($0) }
        guard values.count == 12 else { return nil }
        var matrix = matrix_identity_float4x4
        matrix.columns.0 = simd_float4(values[0], values[1], values[2], 0)
        matrix.columns.1 = simd_float4(values[3], values[4], values[5], 0)
        matrix.columns.2 = simd_float4(values[6], values[7], values[8], 0)
        matrix.columns.3 = simd_float4(values[9], values[10], values[11], 1)
        return matrix
    }
}
