import Foundation

enum ModelFormat: String, CaseIterable, Codable {
    case obj
    case stl
    case threeMF = "3mf"
    case usdz

    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "obj": self = .obj
        case "stl": self = .stl
        case "3mf": self = .threeMF
        case "usdz", "usdc", "usd": self = .usdz
        default: return nil
        }
    }

    static var scannableExtensions: Set<String> { ["stl", "obj", "3mf", "usdz"] }

    var displayName: String {
        switch self {
        case .obj: "OBJ"
        case .stl: "STL"
        case .threeMF: "3MF"
        case .usdz: "USDZ"
        }
    }
}
