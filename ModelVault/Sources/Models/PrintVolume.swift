import Foundation

struct PrintVolume: Codable, Equatable, RawRepresentable {
    static let key = "printerBuildVolume"
    static let standard = PrintVolume(enabled: false, width: 220, depth: 220, height: 250)
    static let limits = 10...2000

    var enabled: Bool
    var width: Int
    var depth: Int
    var height: Int

    init(enabled: Bool, width: Int, depth: Int, height: Int) {
        self.enabled = enabled
        self.width = width
        self.depth = depth
        self.height = height
    }

    init?(rawValue: String) {
        // Store the profile as a single preference so the three axes change together.
        let values = rawValue.split(separator: "|")
        guard values.count == 4, ["0", "1"].contains(values[0]),
              let width = Int(values[1]), let depth = Int(values[2]), let height = Int(values[3]),
              [width, depth, height].allSatisfy(Self.limits.contains) else { return nil }
        self.init(enabled: values[0] == "1", width: width, depth: depth, height: height)
    }

    var rawValue: String { "\(enabled ? 1 : 0)|\(width)|\(depth)|\(height)" }

    var dimensions: String { "\(width) × \(depth) × \(height) mm" }

    func fits(_ model: SIMD3<Float>) -> Bool {
        oversizedAxes(model).isEmpty
    }

    func oversizedAxes(_ model: SIMD3<Float>) -> [String] {
        zip(["Breite", "Tiefe", "Höhe"], zip([model.x, model.y, model.z], [width, depth, height]))
            .compactMap { axis, values in
                values.0 > Float(values.1) ? axis : nil
            }
    }

    /// Uniform scale in the current orientation. A flat model imposes no limit on its zero axis.
    func fittingScale(for model: SIMD3<Float>) -> Float {
        let dimensions = [model.x, model.y, model.z]
        let limits = [width, depth, height]
        return zip(dimensions, limits).reduce(Float(1)) { scale, values in
            guard values.0 > 0 else { return scale }
            return min(scale, (Float(values.1) / values.0).nextDown)
        }
    }
}
