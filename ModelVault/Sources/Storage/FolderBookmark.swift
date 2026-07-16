import Foundation

struct FolderBookmark: Identifiable, Codable, Hashable {
    let id: UUID
    var displayName: String
    var bookmarkData: Data
}
