import Foundation
import Observation

/// Persists security-scoped bookmarks for folders the user has explicitly granted access to
/// (e.g. via the folder picker), so ModelVault can rescan them across app launches.
@MainActor
@Observable
final class BookmarkStore {
    private(set) var folders: [FolderBookmark] = []
    private let storeURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        storeURL = appSupport.appendingPathComponent("folderBookmarks.json")
        load()
    }

    @discardableResult
    func addFolder(pickedURL: URL) throws -> FolderBookmark {
        let needsStop = pickedURL.startAccessingSecurityScopedResource()
        defer { if needsStop { pickedURL.stopAccessingSecurityScopedResource() } }

        // Linking the same folder twice used to list every model in it twice.
        let path = pickedURL.standardizedFileURL.path
        if let existing = folders.first(where: { resolve($0)?.standardizedFileURL.path == path }) { return existing }

        let data = try pickedURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let entry = FolderBookmark(id: UUID(), displayName: pickedURL.lastPathComponent, bookmarkData: data)
        folders.append(entry)
        save()
        return entry
    }

    func removeFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        save()
    }

    /// Resolves a bookmark to a URL, refreshing the stored bookmark if it was stale.
    func resolve(_ bookmark: FolderBookmark) -> URL? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark.bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }

        if isStale {
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            if let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
               let index = folders.firstIndex(where: { $0.id == bookmark.id }) {
                folders[index].bookmarkData = refreshed
                save()
            }
        }
        return url
    }

    func bookmark(for id: UUID) -> FolderBookmark? {
        folders.first { $0.id == id }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        folders = (try? JSONDecoder().decode([FolderBookmark].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
