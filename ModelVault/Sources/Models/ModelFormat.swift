import Foundation
import SwiftUI

enum ModelFormat: String, CaseIterable, Codable {
    case obj
    case stl
    case threeMF = "3mf"
    case usdz
    case ply

    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "obj": self = .obj
        case "stl": self = .stl
        case "3mf": self = .threeMF
        case "usdz", "usdc", "usd": self = .usdz
        case "ply": self = .ply
        default: return nil
        }
    }

    static var scannableExtensions: Set<String> { ["stl", "obj", "3mf", "usdz", "usdc", "usd", "ply"] }

    var displayName: String {
        switch self {
        case .obj: "OBJ"
        case .stl: "STL"
        case .threeMF: "3MF"
        case .usdz: "USDZ"
        case .ply: "PLY"
        }
    }

    /// STL and 3MF are printing formats authored Z-up in millimeters; everything else
    /// (OBJ/USDZ/PLY via Model I/O, CAD exports, scans) follows SceneKit's Y-up convention.
    var isZUpMillimeter: Bool {
        self == .stl || self == .threeMF
    }

    var tint: Color {
        switch self {
        case .stl: Color(red: 0.18, green: 0.62, blue: 0.98)
        case .obj: Color(red: 0.62, green: 0.42, blue: 0.98)
        case .threeMF: Color(red: 0.16, green: 0.78, blue: 0.56)
        case .usdz: Color(red: 0.98, green: 0.55, blue: 0.20)
        case .ply: Color(red: 0.95, green: 0.35, blue: 0.55)
        }
    }
}
