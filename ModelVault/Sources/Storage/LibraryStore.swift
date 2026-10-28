import Foundation
import Observation
import SceneKit
import UIKit

/// A transient message shown at the bottom of the library after imports or errors.
struct LibraryBanner: Identifiable, Equatable {
    enum Style { case success, warning, error, progress }
    let id = UUID()
    let title: String
    var detail: String?
    var style: Style
}

/// Owns the merged list of discovered 3D model files: those in the app's own Documents folder
/// plus any user-granted folders (persisted as security-scoped bookmarks in BookmarkStore).
@MainActor
@Observable
final class LibraryStore {
    private(set) var models: [ModelFile] = []
    private(set) var isScanning = false
    private(set) var hasScannedOnce = false
    /// Files in linked iCloud folders that are still downloading to this device.
    private(set) var pendingCloudDownloads = 0
    private(set) var favorites: Set<String> = []
    var banner: LibraryBanner?

    let bookmarkStore = BookmarkStore()
    let thumbnailCache = ThumbnailCache()
    private let renderGate = RenderGate(limit: 2)
    private let favoritesURL: URL
    private var bannerTask: Task<Void, Never>?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        favoritesURL = appSupport.appendingPathComponent("favorites.json")
        if let data = try? Data(contentsOf: favoritesURL),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            favorites = Set(stored)
        }
    }

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var totalSizeBytes: Int64 { models.reduce(0) { $0 + $1.sizeBytes } }

    // MARK: Scanning

    func rescan() async {
        guard !isScanning else { return }
        isScanning = true
        defer {
            isScanning = false
            hasScannedOnce = true
        }

        let roots: [(url: URL, sourceID: UUID?)] = [(documentsURL, nil)] + bookmarkStore.folders.compactMap { bookmark in
            bookmarkStore.resolve(bookmark).map { ($0, bookmark.id) }
        }

        let result = await Task.detached(priority: .userInitiated) {
            var found: [ModelFile] = []
            var pending = 0
            for root in roots {
                let scoped = root.sourceID != nil && root.url.startAccessingSecurityScopedResource()
                defer { if scoped { root.url.stopAccessingSecurityScopedResource() } }
                let scan = LibraryStore.scanFolder(root.url, sourceID: root.sourceID)
                found += scan.models
                pending += scan.pendingCloud
            }
            found.sort { $0.modifiedDate > $1.modifiedDate }
            return (found, pending)
        }.value

        models = result.0
        pendingCloudDownloads = result.1
    }

    func model(at url: URL) -> ModelFile? {
        let path = url.standardizedFileURL.path
        return models.first { $0.url.standardizedFileURL.path == path }
    }

    // MARK: Thumbnails

    func thumbnail(for model: ModelFile) async -> UIImage? {
        let cache = thumbnailCache
        let gate = renderGate
        let scopeURL = securityScopeURL(for: model)
        return await Task.detached(priority: .utility) {
            if let cached = cache.cachedImage(for: model) { return cached }
            await gate.acquire()
            let image = LibraryStore.accessing(scopeURL) { () -> UIImage? in
                guard let scene = try? ModelLoader.loadScene(from: model.url, format: model.format) else { return nil }
                return ThumbnailRenderer.render(scene: scene)
            }
            await gate.release()
            if let image { cache.store(image, for: model) }
            return image
        }.value
    }

    // MARK: Security scope

    /// The bookmarked folder whose security scope must be active to read `model`, if any.
    func securityScopeURL(for model: ModelFile) -> URL? {
        guard let sourceID = model.sourceID, let bookmark = bookmarkStore.bookmark(for: sourceID) else { return nil }
        return bookmarkStore.resolve(bookmark)
    }

    nonisolated static func accessing<T>(_ scopeURL: URL?, _ body: () throws -> T) rethrows -> T {
        let started = scopeURL?.startAccessingSecurityScopedResource() ?? false
        defer { if started { scopeURL?.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    /// Runs `body` with a URL that is guaranteed to be readable, resolving and starting
    /// security-scoped access for bookmarked folders as needed.
    func withSecurityScopedAccess<T>(for model: ModelFile, _ body: (URL) throws -> T) rethrows -> T {
        try LibraryStore.accessing(securityScopeURL(for: model)) { try body(model.url) }
    }

    /// Loads a model's scene off the main actor (large STLs can take seconds to parse).
    func loadScene(for model: ModelFile, normalized: Bool = true) async throws -> SCNSceneBox {
        let scopeURL = securityScopeURL(for: model)
        return try await Task.detached(priority: .userInitiated) {
            try LibraryStore.accessing(scopeURL) {
                SCNSceneBox(scene: try ModelLoader.loadScene(from: model.url, format: model.format, normalized: normalized))
            }
        }.value
    }

    // MARK: Sharing & export

    /// A URL the share sheet can read. Files in linked folders are only readable while their
    /// security scope is held, which the share sheet can't do, so those are copied first.
    func shareableURL(for model: ModelFile) async throws -> URL {
        guard let scopeURL = securityScopeURL(for: model) else { return model.url }
        return try await Task.detached(priority: .userInitiated) {
            try LibraryStore.accessing(scopeURL) {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent(model.url.lastPathComponent)
                try FileManager.default.copyItem(at: model.url, to: copy)
                return copy
            }
        }.value
    }

    /// Converts any library model to a print-ready binary STL in a temporary folder.
    func exportSTL(for model: ModelFile) async throws -> URL {
        let scopeURL = securityScopeURL(for: model)
        return try await Task.detached(priority: .userInitiated) {
            try LibraryStore.accessing(scopeURL) {
                let scene = try ModelLoader.loadScene(from: model.url, format: model.format, normalized: false)
                return try STLExporter.exportTemporary(scene: scene, model: model)
            }
        }.value
    }

    // MARK: Folders

    func addFolder(_ pickedURL: URL) {
        do {
            let folder = try bookmarkStore.addFolder(pickedURL: pickedURL)
            Task {
                let before = models.count
                await rescan()
                let added = models.count - before
                showBanner(LibraryBanner(
                    title: "„\(folder.displayName)“ verknüpft",
                    detail: added > 0 ? "\(added) Modelle gefunden" : "Noch keine Modelle darin – neue Dateien erscheinen automatisch.",
                    style: .success
                ))
            }
        } catch {
            showBanner(LibraryBanner(title: "Ordner konnte nicht verknüpft werden", detail: error.localizedDescription, style: .error))
        }
    }

    func removeFolder(_ id: UUID) {
        bookmarkStore.removeFolder(id)
        Task { await rescan() }
    }

    func modelCount(inSource id: UUID?) -> Int {
        models.filter { $0.sourceID == id }.count
    }

    // MARK: Importing

    /// Imports picked, shared, dropped or downloaded files and reports the outcome in a banner.
    /// Returns the library entries for the newly imported files.
    @discardableResult
    func importFiles(_ urls: [URL]) async -> [ModelFile] {
        guard !urls.isEmpty else { return [] }
        showBanner(LibraryBanner(title: "Wird importiert …", style: .progress), autoHide: false)
        let documents = documentsURL
        let report = await Task.detached(priority: .userInitiated) {
            ImportService.importItems(urls, into: documents)
        }.value
        await rescan()
        present(report)
        return report.imported.compactMap { model(at: $0) }
    }

    @discardableResult
    func importProviders(_ providers: [NSItemProvider]) async -> [ModelFile] {
        showBanner(LibraryBanner(title: "Wird importiert …", style: .progress), autoHide: false)
        let urls = await ImportService.materialize(providers)
        guard !urls.isEmpty else {
            showBanner(LibraryBanner(title: "Nichts zum Importieren", detail: "Es wurden keine Dateien übergeben.", style: .warning))
            return []
        }
        return await importFiles(urls)
    }

    @discardableResult
    func importLink(_ text: String) async -> [ModelFile] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://" + trimmed), url.host != nil else {
            showBanner(LibraryBanner(title: "Ungültiger Link", detail: ImportError.invalidLink.localizedDescription, style: .error))
            return []
        }
        showBanner(LibraryBanner(title: "Wird heruntergeladen …", detail: url.host, style: .progress), autoHide: false)
        do {
            let file = try await ImportService.download(url)
            return await importFiles([file])
        } catch {
            showBanner(LibraryBanner(title: "Download fehlgeschlagen", detail: error.localizedDescription, style: .error))
            return []
        }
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
        ImportService.uniqueDestination(for: documentsURL.appendingPathComponent(fileName))
    }

    private func present(_ report: ImportReport) {
        let style: LibraryBanner.Style = report.imported.isEmpty
            ? (report.hasProblems ? .error : .warning)
            : (report.hasProblems ? .warning : .success)
        showBanner(LibraryBanner(title: report.title, detail: report.detail, style: style))
    }

    // MARK: Editing

    func isFavorite(_ model: ModelFile) -> Bool { favorites.contains(model.id) }

    func toggleFavorite(_ model: ModelFile) {
        if favorites.contains(model.id) {
            favorites.remove(model.id)
        } else {
            favorites.insert(model.id)
        }
        saveFavorites()
    }

    func rename(_ model: ModelFile, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        guard !trimmed.isEmpty, trimmed != model.displayName else { return }
        do {
            let destination = try withSecurityScopedAccess(for: model) { url -> URL in
                let target = ImportService.uniqueDestination(
                    for: url.deletingLastPathComponent().appendingPathComponent(trimmed).appendingPathExtension(url.pathExtension)
                )
                try FileManager.default.moveItem(at: url, to: target)
                return target
            }
            let wasFavorite = isFavorite(model)
            thumbnailCache.invalidate(for: model)
            if wasFavorite { favorites.remove(model.id) }
            await rescan()
            if wasFavorite, let renamed = self.model(at: destination) {
                favorites.insert(renamed.id)
            }
            saveFavorites()
        } catch {
            showBanner(LibraryBanner(title: "Umbenennen fehlgeschlagen", detail: error.localizedDescription, style: .error))
        }
    }

    func duplicate(_ model: ModelFile) async {
        do {
            try withSecurityScopedAccess(for: model) { url in
                let target = ImportService.uniqueDestination(
                    for: documentsURL.appendingPathComponent(model.displayName + " Kopie").appendingPathExtension(url.pathExtension)
                )
                try FileManager.default.copyItem(at: url, to: target)
            }
            await rescan()
            showBanner(LibraryBanner(title: "Kopie erstellt", style: .success))
        } catch {
            showBanner(LibraryBanner(title: "Duplizieren fehlgeschlagen", detail: error.localizedDescription, style: .error))
        }
    }

    func delete(_ model: ModelFile) {
        do {
            try withSecurityScopedAccess(for: model) { url in
                try FileManager.default.removeItem(at: url)
            }
            models.removeAll { $0.id == model.id }
            thumbnailCache.invalidate(for: model)
            if favorites.remove(model.id) != nil { saveFavorites() }
        } catch {
            showBanner(LibraryBanner(title: "Löschen fehlgeschlagen", detail: error.localizedDescription, style: .error))
        }
    }

    // MARK: Banner

    func showBanner(_ newBanner: LibraryBanner, autoHide: Bool = true) {
        bannerTask?.cancel()
        banner = newBanner
        guard autoHide else { return }
        let id = newBanner.id
        let seconds: Double = newBanner.style == .success ? 3 : 6
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.banner?.id == id else { return }
            self?.banner = nil
        }
    }

    // MARK: Private

    private func saveFavorites() {
        guard let data = try? JSONEncoder().encode(Array(favorites)) else { return }
        try? data.write(to: favoritesURL, options: .atomic)
    }

    private nonisolated static func scanFolder(_ folder: URL, sourceID: UUID?) -> (models: [ModelFile], pendingCloud: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isDirectoryKey]
        // Hidden files are not skipped by the enumerator so that iCloud placeholders
        // (".Name.stl.icloud") can be found and downloaded; other dotfiles are ignored below.
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else { return ([], 0) }

        let folderPath = folder.standardizedFileURL.path
        var results: [ModelFile] = []
        var pendingCloud = 0
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".") {
                if name.hasSuffix(".icloud") {
                    let realName = String(name.dropFirst().dropLast(".icloud".count))
                    if ModelFormat(fileExtension: (realName as NSString).pathExtension) != nil {
                        let realURL = fileURL.deletingLastPathComponent().appendingPathComponent(realName)
                        try? FileManager.default.startDownloadingUbiquitousItem(at: realURL)
                        pendingCloud += 1
                    }
                } else if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            // Files that iOS parks in Documents/Inbox while handing them over are imported
            // properly by `importFiles`, so they must not show up a second time.
            if sourceID == nil, name == "Inbox" {
                enumerator.skipDescendants()
                continue
            }
            guard let format = ModelFormat(fileExtension: fileURL.pathExtension),
                  let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            // Relative path rather than absolute: the app container path changes with app
            // updates, which used to orphan cached thumbnails (and would orphan favorites).
            let fullPath = fileURL.standardizedFileURL.path
            let relativePath = fullPath.hasPrefix(folderPath) ? String(fullPath.dropFirst(folderPath.count)) : fullPath
            let id = (sourceID?.uuidString ?? "documents") + "|" + relativePath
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
        return (results, pendingCloud)
    }
}

/// Wraps a freshly loaded scene so it can cross from a background task back to the main actor.
struct SCNSceneBox: @unchecked Sendable {
    let scene: SCNScene
}

/// Caps how many thumbnails render at once — a grid of large STLs used to parse them all
/// simultaneously on the main thread and freeze the library.
actor RenderGate {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
