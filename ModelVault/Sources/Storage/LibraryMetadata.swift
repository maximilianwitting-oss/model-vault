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
    /// The editable CAD design this model was saved from (see `CADDesignStore`).
    var designID: UUID?

    var isEmpty: Bool { note.isEmpty && collectionIDs.isEmpty && lastOpened == nil && designID == nil }
}

/// Everything the library remembers about models, persisted as one JSON file in
/// Application Support (favorites used to live in their own `favorites.json`).
struct LibraryMetadata: Codable {
    var favorites: Set<String> = []
    var collections: [ModelCollection] = []
    var models: [String: ModelMeta] = [:]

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
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: LibraryMetadata.fileURL, options: .atomic)
    }

    subscript(meta id: String) -> ModelMeta {
        get { models[id] ?? ModelMeta() }
        set { models[id] = newValue.isEmpty ? nil : newValue }
    }

    /// Carries favorites, notes and collections over when a file is renamed.
    mutating func move(from oldID: String, to newID: String) {
        if favorites.remove(oldID) != nil { favorites.insert(newID) }
        if let meta = models.removeValue(forKey: oldID) { models[newID] = meta }
    }

    mutating func remove(_ id: String) {
        favorites.remove(id)
        models[id] = nil
    }
}
