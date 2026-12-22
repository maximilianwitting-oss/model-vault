import Foundation
import SwiftUI

/// A user-defined group of models ("Halterungen", "Geschenke", …). Membership is stored by
/// model ID, so a model can live in several collections without copying the file.
struct ModelCollection: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var colorIndex: Int

    var color: Color { ModelCollection.palette[colorIndex % ModelCollection.palette.count] }

    static let palette: [Color] = [
        Color(red: 0.20, green: 0.60, blue: 0.98), Color(red: 0.98, green: 0.45, blue: 0.25),
        Color(red: 0.20, green: 0.78, blue: 0.50), Color(red: 0.75, green: 0.40, blue: 0.95),
        Color(red: 0.98, green: 0.75, blue: 0.15), Color(red: 0.95, green: 0.30, blue: 0.50),
        Color(red: 0.15, green: 0.75, blue: 0.80),
    ]
}

/// Per-model information that isn't part of the file itself.
struct ModelMeta: Codable, Equatable {
    var note = ""
    var collectionIDs: Set<UUID> = []
    var lastOpened: Date?
    var pinnedAt: Date?
    var measurementReports: [MeasurementReport]?
    /// The editable CAD design this model was saved from (see `CADDesignStore`).
    var designID: UUID?
    /// See `FilamentColor`; nil follows the library default.
    var filament: String?

    var isEmpty: Bool { filament == nil && note.isEmpty && collectionIDs.isEmpty && lastOpened == nil && pinnedAt == nil && (measurementReports?.isEmpty ?? true) && designID == nil }
}

/// Everything the library remembers about models, persisted as one JSON file in
/// Application Support (favorites used to live in their own `favorites.json`).
struct LibraryMetadata: Codable {
    var favorites: Set<String> = []
    var collections: [ModelCollection] = []
    var models: [String: ModelMeta] = [:]
    /// Optional so that files written before the print list existed still decode.
    var printJobs: [PrintJob]?

    private static var directory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var fileURL: URL { directory.appendingPathComponent("library.json") }

    static func load() -> LibraryMetadata {
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(LibraryMetadata.self, from: data) {
            return stored
        }
        // An unreadable file would be overwritten by the next save; keep it for recovery.
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let backup = directory.appendingPathComponent("library-defekt-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
        var fresh = LibraryMetadata()
        let legacyFavorites = directory.appendingPathComponent("favorites.json")
        if let data = try? Data(contentsOf: legacyFavorites),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            fresh.favorites = Set(stored)
            fresh.save()
            try? FileManager.default.removeItem(at: legacyFavorites)
        }
        return fresh
    }

    func save() {
        try? saveChecked()
    }

    func saveChecked() throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: LibraryMetadata.fileURL, options: .atomic)
    }

    subscript(meta id: String) -> ModelMeta {
        get { models[id] ?? ModelMeta() }
        set { models[id] = newValue.isEmpty ? nil : newValue }
    }

    /// Carries favorites, notes and collections over when a file is renamed.
    mutating func move(from oldID: String, to newID: String) {
        if favorites.remove(oldID) != nil { favorites.insert(newID) }
        if let meta = models.removeValue(forKey: oldID) { models[newID] = meta }
        if let jobs = printJobs {
            printJobs = jobs.map { job in
                var job = job
                if job.modelID == oldID { job.modelID = newID }
                return job
            }
        }
    }

    mutating func remove(_ id: String) {
        favorites.remove(id)
        models[id] = nil
        printJobs?.removeAll { $0.modelID == id }
    }
}
