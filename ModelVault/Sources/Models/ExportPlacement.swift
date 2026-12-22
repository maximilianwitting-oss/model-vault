import Foundation

enum ExportPlacement: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, onSurface, centered, positiveCorner

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Koordinaten beibehalten"
        case .onSurface: "Auf Auflagehöhe"
        case .centered: "Über Ursprung zentrieren"
        case .positiveCorner: "Bei (0, 0, 0) beginnen"
        }
    }

    var detail: String {
        switch self {
        case .original: "Die Lage ergibt sich aus Ausrichtung und Skalierung."
        case .onSurface: "Die Unterkante liegt auf Höhe 0. Die Position in der Ebene bleibt erhalten."
        case .centered: "Die Unterkante liegt auf Höhe 0. Die Grundfläche ist um den Ursprung zentriert."
        case .positiveCorner: "Die kleinsten Koordinaten liegen auf allen drei Achsen bei 0."
        }
    }

    /// Scene axes are X right, Y up, Z toward the viewer. Printer depth is −Z.
    func translation(lower: SIMD3<Float>, upper: SIMD3<Float>, depthIsReversed: Bool) -> SIMD3<Float> {
        switch self {
        case .original: .zero
        case .onSurface: SIMD3(0, -lower.y, 0)
        case .centered:
            SIMD3(-(lower.x + (upper.x - lower.x) / 2), -lower.y, -(lower.z + (upper.z - lower.z) / 2))
        case .positiveCorner: SIMD3(-lower.x, -lower.y, depthIsReversed ? -upper.z : -lower.z)
        }
    }
}
