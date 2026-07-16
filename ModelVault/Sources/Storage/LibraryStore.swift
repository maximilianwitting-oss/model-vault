import Foundation
import Observation
import UIKit

/// Owns the merged list of discovered 3D model files: those in the app's own Documents folder
/// plus any user-granted folders (persisted as security-scoped bookmarks in BookmarkStore).
@MainActor
@Observable
final class LibraryStore {
    private(set) var models: [ModelFile] = []
    private(set) var isScanning = false
    var lastError: String?

    let bookmarkStore = BookmarkStore()
    let thumbnailCache = ThumbnailCache()

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func rescan() async {
        isScanning = true
        defer { isScanning = false }

        var found = LibraryStore.scanFolder(documentsURL, sourceID: nil)

        for bookmark in bookmarkStore.folders {
            guard let url = bookmarkStore.resolve(bookmark) else { continue }
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            found += LibraryStore.scanFolder(url, sourceID: bookmark.id)
        }

        found.sort { $0.modifiedDate > $1.modifiedDate }
        models = found
    }

    func thumbnail(for model: ModelFile) async -> UIImage? {
        if let cached = thumbnailCache.cachedImage(for: model) { return cached }
        let image = withSecurityScopedAccess(for: model) { url -> UIImage? in
            guard let scene = try? ModelLoader.loadScene(from: url, format: model.format) else { return nil }
            return ThumbnailRenderer.render(scene: scene)
        }
        guard let image else { return nil }
        thumbnailCache.store(image, for: model)
        return image
    }

    /// Runs `body` with a URL that is guaranteed to be readable, resolving and starting
    /// security-scoped access for bookmarked folders as needed.
    func withSecurityScopedAccess<T>(for model: ModelFile, _ body: (URL) throws -> T) rethrows -> T {
        guard let sourceID = model.sourceID,
              let bookmark = bookmarkStore.bookmark(for: sourceID),
              let folderURL = bookmarkStore.resolve(bookmark) else {
            return try body(model.url)
        }
        let started = folderURL.startAccessingSecurityScopedResource()
        defer { if started { folderURL.stopAccessingSecurityScopedResource() } }
        return try body(model.url)
    }

    func addFolder(_ pickedURL: URL) {
        do {
            try bookmarkStore.addFolder(pickedURL: pickedURL)
            Task { await rescan() }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeFolder(_ id: UUID) {
        bookmarkStore.removeFolder(id)
        Task { await rescan() }
    }

    /// Copies an externally-picked file (e.g. from the Share Sheet or a document picker)
    /// into the app's own Documents folder so it shows up in the library without a bookmark.
    /// `preferredName`, if given, overrides the source file's own name (e.g. a user-chosen
    /// title for a scan or CAD export) — either way the result never overwrites an existing file.
    @discardableResult
    func importFile(from sourceURL: URL, preferredName: String? = nil) throws -> URL {
        let needsAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if needsAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        let destination = uniqueDocumentsURL(fileName: preferredName ?? sourceURL.lastPathComponent)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination
    }

    /// A Documents-folder destination for `fileName`, disambiguated with a numeric suffix if a
    /// file with that name already exists — so two saves with the same title never collide.
    func uniqueDocumentsURL(fileName: String) -> URL {
        LibraryStore.uniqueDestination(for: documentsURL.appendingPathComponent(fileName))
    }

    func delete(_ model: ModelFile) {
        try? withSecurityScopedAccess(for: model) { url in
            try FileManager.default.removeItem(at: url)
        }
        models.removeAll { $0.id == model.id }
        thumbnailCache.invalidate(for: model)
    }

    private static func scanFolder(_ folder: URL, sourceID: UUID?) -> [ModelFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var results: [ModelFile] = []
        for case let fileURL as URL in enumerator {
            guard ModelFormat.scannableExtensions.contains(fileURL.pathExtension.lowercased()),
                  let format = ModelFormat(fileExtension: fileURL.pathExtension) else { continue }
            guard let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            ), values.isRegularFile == true else { continue }

            let id = (sourceID?.uuidString ?? "documents") + "|" + fileURL.path
            results.append(ModelFile(
                id: id,
                url: fileURL,
                format: format,
                displayName: fileURL.deletingPathExtension().lastPathComponent,
                sizeBytes: Int64(values.fileSize ?? 0),
                modifiedDate: values.contentModificationDate ?? .distantPast,
                sourceID: sourceID
            ))
        }
        return results
    }

    private static func uniqueDestination(for url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let folder = url.deletingLastPathComponent()
        var counter = 1
        var candidate = url
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }
}
