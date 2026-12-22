import SwiftUI
import UIKit

/// The color a model is shown in. Printing formats carry no color of their own, so ModelVault
/// shows them in a filament color — the library default or one picked per model.
///
/// Stored as a string: a preset ID ("orange"), a custom "#RRGGBB" or `originalKey`.
struct FilamentColor: Identifiable, Hashable {
    let id: String
    let name: String
    let hex: UInt32

    var uiColor: UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    var color: Color { Color(uiColor: uiColor) }

    static let defaultsKey = "defaultFilament"
    /// Keeps whatever materials the file itself contains.
    static let originalKey = "original"

    static let presets: [FilamentColor] = [
        .init(id: "orange", name: "Signalorange", hex: 0xF2702A),
        .init(id: "yellow", name: "Sonnengelb", hex: 0xF4B92F),
        .init(id: "green", name: "Waldgrün", hex: 0x3E9B5F),
        .init(id: "mint", name: "Mint", hex: 0x7CCFB6),
        .init(id: "blue", name: "Kobaltblau", hex: 0x2C6FD1),
        .init(id: "violet", name: "Violett", hex: 0x7C5BC7),
        .init(id: "pink", name: "Altrosa", hex: 0xDE7F9B),
        .init(id: "red", name: "Kirschrot", hex: 0xC93A3E),
        .init(id: "white", name: "Naturweiß", hex: 0xEDEAE2),
        .init(id: "silver", name: "Silbergrau", hex: 0xA3A9B0),
        .init(id: "graphite", name: "Graphit", hex: 0x474C54),
    ]

    static func resolve(_ key: String) -> FilamentColor? {
        if let preset = presets.first(where: { $0.id == key }) { return preset }
        guard key.hasPrefix("#"), let value = UInt32(key.dropFirst(), radix: 16) else { return nil }
        return FilamentColor(id: key, name: "Eigene Farbe", hex: value)
    }

    static func customKey(for color: UIColor) -> String {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    static var libraryDefaultKey: String {
        let stored = UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        return resolve(stored) == nil ? presets[0].id : stored
    }
}

/// How a model is painted: an explicit choice recolors everything, the library default only
/// replaces the neutral gray of files that don't bring their own colors.
struct ModelPaint: Equatable, Sendable {
    let key: String
    let isExplicit: Bool

    var uiColor: UIColor? { FilamentColor.resolve(key)?.uiColor }
    /// Part of the thumbnail cache key, so a new color renders a new image.
    var cacheKey: String { (isExplicit ? "x-" : "d2-") + key }
}
