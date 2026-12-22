import Foundation

enum ExportAxis: String, Codable, CaseIterable {
    case width, depth, height

    var title: String {
        switch self {
        case .width: "Breite"
        case .depth: "Tiefe"
        case .height: "Höhe"
        }
    }

    func dimension(in size: SIMD3<Float>) -> Float {
        switch self {
        case .width: size.x
        case .depth: size.y
        case .height: size.z
        }
    }
}

struct ExportTemplate: Identifiable, Codable {
    static let storageKey = "exportTemplates"

    enum Sizing: Codable, Sendable {
        case percent(Double)
        case target(axis: ExportAxis, millimeters: Double)

        func scale(for size: SIMD3<Float>) -> Float? {
            let ratio: Double
            switch self {
            case .percent(let value):
                ratio = value / 100
            case .target(let axis, let millimeters):
                let original = Double(axis.dimension(in: size))
                guard original.isFinite, original > 0 else { return nil }
                ratio = millimeters / original
            }
            guard ratio.isFinite, (0.01...10).contains(ratio) else { return nil }
            return Float(ratio)
        }

        var summary: String {
            switch self {
            case .percent(let value):
                value.formatted(.number.precision(.fractionLength(0...2))) + " %"
            case .target(let axis, let millimeters):
                axis.title + " " + millimeters.formatted(.number.precision(.fractionLength(0...3))) + " mm"
            }
        }
    }

    var id: UUID
    var name: String
    let format: ExportFormat
    let sizing: Sizing
    let orientation: ExportOrientation
    let placement: ExportPlacement
}
