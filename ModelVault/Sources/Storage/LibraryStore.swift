import Foundation
import Observation
import SceneKit
import SwiftUI
import UIKit

/// A transient message shown at the bottom of the library after imports or errors.
struct LibraryBanner: Identifiable, Equatable {
    enum Style { case success, warning, error, progress }
    let id = UUID()
    let title: String
    var importActivityID: UUID? = nil
    var detail: String?
    var style: Style
    /// Trash entries the banner's "Rückgängig" button brings back.
    var undoTrashIDs: [UUID] = []
}

/// Owns the merged list of discovered 3D model files: those in the app's own Documents folder
/// plus any user-granted folders (persisted as security-scoped bookmarks in BookmarkStore).
@MainActor
@Observable
final class LibraryStore {
    private(set) var models: [ModelFile] = []
    private(set) var isScanning = false
    private(set) var hasScannedOnce = false
    /// Bumped to make visible thumbnails render again (e.g. after clearing the cache).
    private(set) var thumbnailGeneration = 0
    /// Files in linked iCloud folders that are still downloading to this device.
    private(set) var pendingCloudDownloads = 0
    private(set) var metadata = LibraryMetadata.load()
    private(set) var trash = ModelTrash.entries()
    private(set) var importHistory = ImportHistoryStorage.load(documents: .documentsDirectory)
    var banner: LibraryBanner?

    let bookmarkStore = BookmarkStore()
    let thumbnailCache = ThumbnailCache()
    private let renderGate = RenderGate(limit: 2)
    private let importQueue = ImportQueue()
    private var fileMutation = 0
    private var scanWaiters: [CheckedContinuation<Void, Never>] = []
    private var bannerTask: Task<Void, Never>?
    /// Old → new model ID after a rename, so an open viewer keeps following its file.
    private var renamedIDs: [String: String] = [:]
    @ObservationIgnored private var metricsCache: [String: ModelMetrics] = [:]

    var favorites: Set<String> { metadata.favorites }
    var collections: [ModelCollection] { metadata.collections }

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var totalSizeBytes: Int64 { models.reduce(0) { $0 + $1.sizeBytes } }

    // MARK: Scanning

    func rescan() async {
        if isScanning {
            await withCheckedContinuation { scanWaiters.append($0) }
            return
        }
        isScanning = true
        defer {
            isScanning = false
            hasScannedOnce = true
            let waiters = scanWaiters
            scanWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }

        while true {
            let revision = fileMutation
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

            guard revision == fileMutation else { continue }
            models = result.0
            pendingCloudDownloads = result.1
            break
        }
    }

    func model(at url: URL) -> ModelFile? {
        let path = url.standardizedFileURL.path
        return models.first { $0.url.standardizedFileURL.path == path }
    }

    /// The up-to-date entry for `model`, following renames made since it was captured.
    func current(_ model: ModelFile) -> ModelFile {
        var id = model.id
        if let currentID = renamedIDs[id] { id = currentID }
        return models.first { $0.id == id } ?? model
    }

    /// Whether two captured entries are the same library model, even after a rename or edit.
    func isSame(_ a: ModelFile, _ b: ModelFile) -> Bool {
        (renamedIDs[a.id] ?? a.id) == (renamedIDs[b.id] ?? b.id)
    }

    // MARK: Filament color

    func paint(for model: ModelFile) -> ModelPaint {
        if let key = metadata[meta: model.id].filament { return ModelPaint(key: key, isExplicit: true) }
        return ModelPaint(key: FilamentColor.libraryDefaultKey, isExplicit: false)
    }

    /// nil goes back to the library default.
    func setFilament(_ key: String?, for model: ModelFile) {
        metadata[meta: model.id].filament = key
        metadata.save()
    }

    // MARK: Print list

    var printJobs: [PrintJob] { metadata.printJobs ?? [] }

    /// Entries whose model is currently in the library (a linked folder may be offline).
    var openPrintCount: Int {
        let ids = Set(models.map(\.id))
        return printJobs.reduce(0) { $0 + (!$1.isPrinted && ids.contains($1.modelID) ? 1 : 0) }
    }

    func isQueued(_ model: ModelFile) -> Bool {
        printJobs.contains { $0.modelID == model.id && !$0.isPrinted }
    }

    func hasBeenPrinted(_ model: ModelFile) -> Bool {
        printJobs.contains { $0.modelID == model.id && $0.isPrinted }
    }

    func enqueue(_ models: [ModelFile]) {
        let new = models.filter { !isQueued($0) }
        metadata.printJobs = printJobs + new.map {
            PrintJob(id: UUID(), modelID: $0.id, copies: 1, addedAt: .now, printedAt: nil)
        }
        metadata.save()
        let title = switch new.count {
        case 0: "Steht schon auf der Druckliste"
        case 1: "„\(new[0].displayName)“ steht auf der Druckliste"
        default: "\(new.count) Modelle stehen auf der Druckliste"
        }
        showBanner(LibraryBanner(title: title, style: .success))
    }

    func dequeue(_ model: ModelFile) {
        updateJobs { $0.removeAll { $0.modelID == model.id && !$0.isPrinted } }
    }

    func removeJob(_ id: UUID) {
        updateJobs { $0.removeAll { $0.id == id } }
    }

    func setCopies(_ copies: Int, for id: UUID) {
        updateJob(id) { $0.copies = min(max(copies, PrintJob.copyLimits.lowerBound), PrintJob.copyLimits.upperBound) }
    }

    func setPrinted(_ printed: Bool, for id: UUID) {
        updateJob(id) { $0.printedAt = printed ? .now : nil }
    }

    func clearPrintedJobs() {
        updateJobs { $0.removeAll(where: \.isPrinted) }
    }

    /// Reorders the open entries that are visible in the list.
    func moveOpenJobs(_ ids: [UUID], from source: IndexSet, to destination: Int) {
        var order = ids
        order.move(fromOffsets: source, toOffset: destination)
        updateJobs { jobs in
            let byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
            let moved = Set(order)
            jobs = order.compactMap { byID[$0] } + jobs.filter { !moved.contains($0.id) }
        }
    }

    private func updateJob(_ id: UUID, _ change: (inout PrintJob) -> Void) {
        updateJobs { jobs in
            if let index = jobs.firstIndex(where: { $0.id == id }) { change(&jobs[index]) }
        }
    }

    private func updateJobs(_ change: (inout [PrintJob]) -> Void) {
        var jobs = printJobs
        change(&jobs)
        metadata.printJobs = jobs
        metadata.save()
    }

    /// Measurements for list rows; each file version is only analyzed once per launch.
    func cachedMetrics(for model: ModelFile) async -> ModelMetrics? {
        let key = "\(model.id)|\(model.modifiedDate.timeIntervalSince1970)"
        if let cached = metricsCache[key] { return cached }
        await renderGate.acquire()
        let result = try? await metrics(for: model)
        await renderGate.release()
        metricsCache[key] = result
        return result
    }

    // MARK: Thumbnails

    func thumbnail(for model: ModelFile) async -> UIImage? {
        let cache = thumbnailCache
        let gate = renderGate
        let scopeURL = securityScopeURL(for: model)
        let paint = self.paint(for: model)
        return await Task.detached(priority: .utility) {
            if let cached = cache.cachedImage(for: model, paint: paint) { return cached }
            await gate.acquire()
            let image = LibraryStore.accessing(scopeURL) { () -> UIImage? in
                guard let scene = try? ModelLoader.loadScene(from: model.url, format: model.format) else { return nil }
                ModelPainter.apply(paint, format: model.format, to: scene.rootNode)
                return ThumbnailRenderer.render(scene: scene)
            }
            await gate.release()
            if let image { cache.store(image, for: model, paint: paint) }
            return image
        }.value
    }

    func reloadThumbnails() async {
        thumbnailGeneration += 1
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

    /// Converts any library model to a print-ready mesh file (STL or OBJ, in millimeters,
    /// optionally scaled) in a temporary folder.
    func export(_ model: ModelFile, as format: ExportFormat = .stl, scale: Float = 1,
                orientation: ExportOrientation = .original, placement: ExportPlacement = .original,
                sizing: ExportTemplate.Sizing? = nil) async throws -> URL {
        let scopeURL = securityScopeURL(for: model)
        return try await Task.detached(priority: .userInitiated) {
            try LibraryStore.accessing(scopeURL) {
                let scene = try ModelLoader.loadScene(from: model.url, format: model.format, normalized: false)
                return try MeshFileExporter.exportTemporary(scene: scene, model: model, format: format, scale: scale, orientation: orientation, placement: placement, sizing: sizing)
            }
        }.value
    }

    /// Measures a model in its native units (dimensions, volume, printability).
    func metrics(for model: ModelFile) async throws -> ModelMetrics {
        let scopeURL = securityScopeURL(for: model)
        return try await Task.detached(priority: .userInitiated) {
            try LibraryStore.accessing(scopeURL) {
                let scene = try ModelLoader.loadScene(from: model.url, format: model.format, normalized: false)
                return ModelMetrics.measure(scene: scene, format: model.format)
            }
        }.value
    }

    /// Renders the model in its filament color as a PNG for messages, listings or social media.
    func snapshotURL(for model: ModelFile) async throws -> URL {
        let paint = self.paint(for: model)
        let box = try await loadScene(for: model)
        return try await Task.detached(priority: .userInitiated) {
            ModelPainter.apply(paint, format: model.format, to: box.scene.rootNode)
            let background = UIColor(red: 0.95, green: 0.96, blue: 0.975, alpha: 1)
            guard let data = ThumbnailRenderer.render(scene: box.scene, size: CGSize(width: 2048, height: 2048), background: background)?.pngData()
            else { throw ModelLoaderError.parsingFailed("Das Bild konnte nicht erzeugt werden") }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Bild-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(model.displayName).appendingPathExtension("png")
            try data.write(to: url)
            return url
        }.value
    }

    /// Share-sheet-ready URLs for several models at once.
    func shareableURLs(for models: [ModelFile]) async -> [URL] {
        var urls: [URL] = []
        for model in models {
            if let url = try? await shareableURL(for: model) { urls.append(url) }
        }
        return urls
    }

    // MARK: Folders

    func addFolder(_ pickedURL: URL) {
        do {
            let folder = try bookmarkStore.addFolder(pickedURL: pickedURL)
            Task {
                fileMutation += 1
                await rescan()
                let added = modelCount(inSource: folder.id)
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
        fileMutation += 1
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
        let report = await importQueue.run(urls, into: documents)
        fileMutation += 1
        await rescan()
        present(report)
        // Files that were already there count too: re-importing one opens the existing copy, and
        // picking two files never opens just the one that happened to be new.
        return (report.imported + report.existing).compactMap { model(at: $0) }
    }

    @discardableResult
    func importProviders(_ providers: [NSItemProvider]) async -> [ModelFile] {
        showBanner(LibraryBanner(title: "Wird importiert …", style: .progress), autoHide: false)
        let urls = await ImportService.materialize(providers)
        guard !urls.isEmpty else {
            present(ImportReport(failures: ["Aus der Auswahl konnten keine Dateien übernommen werden."]))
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
            present(ImportReport(failures: ["Download: " + error.localizedDescription]))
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
        let activity = ImportActivity(report: report)
        importHistory.insert(activity, at: 0)
        if importHistory.count > 20 { importHistory.removeLast() }
        var detail = report.detail
        do {
            try ImportHistoryStorage.save(importHistory, documents: documentsURL)
        } catch {
            detail = [detail, "Der Importverlauf konnte nicht gespeichert werden."].compactMap { $0 }.joined(separator: " · ")
        }
        showBanner(LibraryBanner(title: report.title, importActivityID: activity.id, detail: detail, style: style))
    }

    func clearImportHistory() throws {
        try ImportHistoryStorage.save([], documents: documentsURL)
        importHistory = []
        if banner?.importActivityID != nil { banner = nil }
    }

    // MARK: Editing

    func isFavorite(_ model: ModelFile) -> Bool { metadata.favorites.contains(model.id) }

    func toggleFavorite(_ model: ModelFile) {
        if metadata.favorites.remove(model.id) == nil {
            metadata.favorites.insert(model.id)
        }
        metadata.save()
    }

    /// Favorites all of `models`, or un-favorites them if every one already is a favorite.
    func toggleFavorite(_ models: [ModelFile]) {
        let allFavorite = models.allSatisfy(isFavorite)
        for model in models {
            if allFavorite { metadata.favorites.remove(model.id) } else { metadata.favorites.insert(model.id) }
        }
        metadata.save()
    }

    // MARK: Editable designs

    func hasDesign(_ model: ModelFile) -> Bool {
        metadata[meta: model.id].designID.map(CADDesignStore.exists) ?? false
    }

    func design(for model: ModelFile) -> (id: UUID, design: CADDesign)? {
        guard let id = metadata[meta: model.id].designID, let design = CADDesignStore.load(id) else { return nil }
        return (id, design)
    }

    /// Saves the editor's design for the model file at `url` (call after the file is written).
    func attachDesign(_ design: CADDesign, id: UUID? = nil, toModelAt url: URL) async {
        // Restarts a scan that is already running, which may have passed this file already.
        fileMutation += 1
        await rescan()
        guard let model = model(at: url) else { return }
        let designID = id ?? metadata[meta: model.id].designID ?? UUID()
        do {
            try CADDesignStore.save(design, id: designID)
            metadata[meta: model.id].designID = designID
            metadata.save()
        } catch {
            showBanner(LibraryBanner(title: "Entwurf nicht gespeichert", detail: error.localizedDescription, style: .warning))
        }
    }

    // MARK: Notes & collections

    func note(for model: ModelFile) -> String { metadata[meta: model.id].note }

    func setNote(_ note: String, for model: ModelFile) {
        metadata[meta: model.id].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.save()
    }

    func measurementReports(for model: ModelFile) -> [MeasurementReport] {
        metadata[meta: model.id].measurementReports ?? []
    }

    func saveMeasurementReport(_ report: MeasurementReport, for model: ModelFile) throws {
        var updated = metadata
        updated[meta: model.id].measurementReports = [report] + measurementReports(for: model)
        try updated.saveChecked()
        metadata = updated
    }

    func removeMeasurementReport(_ report: MeasurementReport, from model: ModelFile) throws {
        var updated = metadata
        updated[meta: model.id].measurementReports = measurementReports(for: model).filter { $0.id != report.id }
        try updated.saveChecked()
        metadata = updated
    }

    func lastOpened(_ model: ModelFile) -> Date? { metadata[meta: model.id].lastOpened }

    func isPinned(_ model: ModelFile) -> Bool { metadata[meta: model.id].pinnedAt != nil }

    func togglePin(_ model: ModelFile) {
        metadata[meta: model.id].pinnedAt = isPinned(model) ? nil : .now
        metadata.save()
    }

    func pinnedModels() -> [ModelFile] {
        models.compactMap { model in metadata[meta: model.id].pinnedAt.map { (model, $0) } }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    func markOpened(_ model: ModelFile) {
        metadata[meta: model.id].lastOpened = .now
        metadata.save()
    }

    /// Most recently opened models, newest first.
    func recentlyOpened(limit: Int) -> [ModelFile] {
        models
            .compactMap { model in lastOpened(model).map { (model, $0) } }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    func collections(of model: ModelFile) -> [ModelCollection] {
        let ids = metadata[meta: model.id].collectionIDs
        return metadata.collections.filter { ids.contains($0.id) }
    }

    func isMember(_ model: ModelFile, of collection: ModelCollection) -> Bool {
        metadata[meta: model.id].collectionIDs.contains(collection.id)
    }

    func modelCount(in collection: ModelCollection) -> Int {
        models.filter { isMember($0, of: collection) }.count
    }

    @discardableResult
    func createCollection(named name: String, adding members: [ModelFile] = []) -> ModelCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let collection = ModelCollection(id: UUID(), name: trimmed, colorIndex: metadata.collections.count)
        metadata.collections.append(collection)
        for model in members { metadata[meta: model.id].collectionIDs.insert(collection.id) }
        metadata.save()
        if !members.isEmpty {
            showBanner(LibraryBanner(title: "Sammlung „\(trimmed)“ erstellt", detail: members.count == 1 ? "1 Modell hinzugefügt" : "\(members.count) Modelle hinzugefügt", style: .success))
        }
        return collection
    }

    func renameCollection(_ collection: ModelCollection, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = metadata.collections.firstIndex(where: { $0.id == collection.id }) else { return }
        metadata.collections[index].name = trimmed
        metadata.save()
    }

    func setColor(_ index: Int, for collection: ModelCollection) {
        guard let position = metadata.collections.firstIndex(where: { $0.id == collection.id }) else { return }
        metadata.collections[position].colorIndex = index
        metadata.save()
    }

    /// Removes the collection only; the models themselves stay in the library.
    func deleteCollection(_ collection: ModelCollection) {
        metadata.collections.removeAll { $0.id == collection.id }
        for id in Array(metadata.models.keys) {
            metadata[meta: id].collectionIDs.remove(collection.id)
        }
        metadata.save()
    }

    func toggle(_ model: ModelFile, in collection: ModelCollection) {
        if metadata[meta: model.id].collectionIDs.remove(collection.id) == nil {
            metadata[meta: model.id].collectionIDs.insert(collection.id)
        }
        metadata.save()
    }

    func add(_ models: [ModelFile], to collection: ModelCollection) {
        for model in models { metadata[meta: model.id].collectionIDs.insert(collection.id) }
        metadata.save()
        showBanner(LibraryBanner(
            title: models.count == 1 ? "Zu „\(collection.name)“ hinzugefügt" : "\(models.count) Modelle zu „\(collection.name)“ hinzugefügt",
            style: .success
        ))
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
            thumbnailCache.invalidate(for: model, paint: paint(for: model))
            fileMutation += 1
            await rescan()
            if let renamed = self.model(at: destination) {
                for alias in Array(renamedIDs.keys) where renamedIDs[alias] == model.id {
                    renamedIDs[alias] = renamed.id
                }
                renamedIDs.removeValue(forKey: renamed.id)
                renamedIDs[model.id] = renamed.id
                metadata.move(from: model.id, to: renamed.id)
                metadata.save()
            }
        } catch {
            showBanner(LibraryBanner(title: "Umbenennen fehlgeschlagen", detail: error.localizedDescription, style: .error))
        }
    }

    func duplicate(_ model: ModelFile) async {
        do {
            let target = try withSecurityScopedAccess(for: model) { url -> URL in
                let target = ImportService.uniqueDestination(
                    for: documentsURL.appendingPathComponent(model.displayName + " Kopie").appendingPathExtension(url.pathExtension)
                )
                try FileManager.default.copyItem(at: url, to: target)
                return target
            }
            fileMutation += 1
            await rescan()
            if let copy = self.model(at: target) {
                metadata[meta: copy.id].filament = metadata[meta: model.id].filament
                metadata.save()
            }
            if let designID = metadata[meta: model.id].designID,
               let copyID = CADDesignStore.duplicate(designID),
               let copy = self.model(at: target) {
                metadata[meta: copy.id].designID = copyID
                metadata.save()
            }
            showBanner(LibraryBanner(title: "Kopie erstellt", style: .success))
        } catch {
            showBanner(LibraryBanner(title: "Duplizieren fehlgeschlagen", detail: error.localizedDescription, style: .error))
        }
    }

    @discardableResult
    func delete(_ model: ModelFile) -> Bool {
        do {
            let trashID = try removeModel(model)
            showBanner(LibraryBanner(title: "„\(model.displayName)“ gelöscht", style: .success, undoTrashIDs: [trashID].compactMap { $0 }))
            return true
        } catch {
            showBanner(LibraryBanner(title: "Löschen fehlgeschlagen", detail: error.localizedDescription, style: .error))
            return false
        }
    }

    func delete(_ models: [ModelFile]) {
        var failed = 0
        var trashIDs: [UUID] = []
        for model in models {
            do {
                if let id = try removeModel(model) { trashIDs.append(id) }
            } catch {
                failed += 1
            }
        }
        let deleted = models.count - failed
        showBanner(LibraryBanner(
            title: deleted == 1 ? "1 Modell gelöscht" : "\(deleted) Modelle gelöscht",
            detail: failed > 0 ? "\(failed) konnten nicht gelöscht werden" : nil,
            style: failed > 0 ? .warning : .success,
            undoTrashIDs: trashIDs
        ))
    }

    func undoDelete(_ ids: [UUID]) async {
        banner = nil
        var failure: Error?
        for entry in trash.filter({ ids.contains($0.id) }) {
            do { try await restore(entry) } catch { failure = error }
        }
        if let failure {
            showBanner(LibraryBanner(title: "Wiederherstellen fehlgeschlagen", detail: failure.localizedDescription, style: .error))
        }
    }

    /// Returns the trash entry, or nil for files in linked folders, which are deleted for good.
    private func removeModel(_ model: ModelFile) throws -> UUID? {
        let details = metadata[meta: model.id]
        var trashID: UUID?
        if model.sourceID == nil {
            let entry = try ModelTrash.move(model, metadata: details, favorite: isFavorite(model),
                                             printJobs: printJobs.filter { $0.modelID == model.id })
            trash.insert(entry, at: 0)
            trashID = entry.id
        } else {
            try withSecurityScopedAccess(for: model) { try FileManager.default.removeItem(at: $0) }
            if let designID = details.designID { CADDesignStore.delete(designID) }
        }
        fileMutation += 1
        models.removeAll { $0.id == model.id }
        thumbnailCache.invalidate(for: model, paint: paint(for: model))
        metadata.remove(model.id)
        metadata.save()
        return trashID
    }

    func restore(_ entry: TrashedModel) async throws {
        let destination = try ModelTrash.restore(entry, to: documentsURL)
        fileMutation += 1
        trash.removeAll { $0.id == entry.id }
        let id = LibraryStore.modelID(path: "/" + destination.lastPathComponent, sourceID: nil)
        var details = entry.metadata
        details.collectionIDs.formIntersection(collections.map(\.id))
        metadata[meta: id] = details
        if entry.favorite { metadata.favorites.insert(id) }
        if let jobs = entry.printJobs, !jobs.isEmpty {
            metadata.printJobs = printJobs + jobs.map { job in
                var job = job
                job.modelID = id
                return job
            }
        }
        metadata.save()
        await rescan()
    }

    func purge(_ entry: TrashedModel) throws {
        try ModelTrash.purge(entry)
        if let designID = entry.metadata.designID { CADDesignStore.delete(designID) }
        trash.removeAll { $0.id == entry.id }
    }

    func emptyTrash() throws {
        for entry in trash { try purge(entry) }
    }

    // MARK: Banner

    func showBanner(_ newBanner: LibraryBanner, autoHide: Bool = true) {
        bannerTask?.cancel()
        banner = newBanner
        guard autoHide else { return }
        let id = newBanner.id
        let seconds: Double = newBanner.style == .success && newBanner.undoTrashIDs.isEmpty ? 3 : 6
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.banner?.id == id else { return }
            self?.banner = nil
        }
    }

    // MARK: Private

    /// `path` is relative to the source folder and starts with a slash.
    private nonisolated static func modelID(path: String, sourceID: UUID?) -> String {
        (sourceID?.uuidString ?? "documents") + "|" + path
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
            let id = modelID(path: relativePath, sourceID: sourceID)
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
