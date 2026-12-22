import Foundation

/// One entry of the print list: a library model, how often it should be printed and whether
/// it is done.
struct PrintJob: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var modelID: String
    var copies: Int
    let addedAt: Date
    var printedAt: Date?

    static let copyLimits = 1...99
    var isPrinted: Bool { printedAt != nil }
}
