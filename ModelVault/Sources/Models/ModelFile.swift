import Foundation

struct ModelFile: Identifiable, Hashable {
    let id: String
    let url: URL
    let format: ModelFormat
    let displayName: String
    let sizeBytes: Int64
    let modifiedDate: Date
    /// nil when the file lives in the app's own Documents folder, otherwise the FolderBookmark it was discovered under.
    let sourceID: UUID?

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    // Equality is synthesized over all fields on purpose: comparing only the ID made SwiftUI
    // skip cards whose file had changed, so they kept showing the old thumbnail and size.
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
