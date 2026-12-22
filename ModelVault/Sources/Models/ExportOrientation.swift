import Foundation

/// Rotation in printer coordinates: X is width, Y is depth, Z is up.
enum ExportOrientation: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, turn, widthUp, widthUpTurned, depthUp, depthUpTurned

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Original"
        case .turn: "Auf dem Druckbett drehen"
        case .widthUp: "Breite nach oben"
        case .widthUpTurned: "Breite nach oben · gedreht"
        case .depthUp: "Tiefe nach oben"
        case .depthUpTurned: "Tiefe nach oben · gedreht"
        }
    }

    private func rotate(_ p: SIMD3<Float>) -> SIMD3<Float> {
        switch self {
        case .original: p
        case .turn: SIMD3(-p.y, p.x, p.z)
        case .widthUp: SIMD3(-p.z, p.y, p.x)
        case .widthUpTurned: SIMD3(-p.y, -p.z, p.x)
        case .depthUp: SIMD3(p.x, -p.z, p.y)
        case .depthUpTurned: SIMD3(p.z, p.x, p.y)
        }
    }

    func dimensions(_ size: SIMD3<Float>) -> SIMD3<Float> {
        let rotated = rotate(size)
        return SIMD3(abs(rotated.x), abs(rotated.y), abs(rotated.z))
    }

    /// The loader and OBJ writer use Y-up. STL converts the result back to printer coordinates.
    func transformScenePoint(_ point: SIMD3<Float>) -> SIMD3<Float> {
        let rotated = rotate(SIMD3(point.x, -point.z, point.y))
        return SIMD3(rotated.x, rotated.z, -rotated.y)
    }
}
