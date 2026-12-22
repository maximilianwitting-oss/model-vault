import Foundation

struct TrashedModel: Codable, Identifiable {
    let id: UUID
    let filename: String
    let size: Int64
    let deletedAt: Date
    let metadata: ModelMeta
    let favorite: Bool
    /// Print list entries that come back together with the model.
    var printJobs: [PrintJob]?

    var displayName: String {
        (filename as NSString).deletingPathExtension
    }
}

enum ModelTrash {
    private static var root: URL {
        URL.applicationSupportDirectory.appending(path: "ModelTrash", directoryHint: .isDirectory)
    }

    private static func folder(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    static func entries() -> [TrashedModel] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> TrashedModel? in
            guard let data = try? Data(contentsOf: folder.appending(path: "entry.json")),
                  let entry = try? JSONDecoder().decode(TrashedModel.self, from: data),
                  folder.lastPathComponent == entry.id.uuidString,
                  FileManager.default.fileExists(atPath: folder.appending(path: "model").path) else { return nil }
            return entry
        }.sorted { $0.deletedAt > $1.deletedAt }
    }

    static func move(_ model: ModelFile, metadata: ModelMeta, favorite: Bool, printJobs: [PrintJob]) throws -> TrashedModel {
        let entry = TrashedModel(id: UUID(), filename: model.url.lastPathComponent, size: model.sizeBytes,
                                 deletedAt: .now, metadata: metadata, favorite: favorite, printJobs: printJobs)
        let folder = folder(for: entry.id)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(entry).write(to: folder.appending(path: "entry.json"), options: .atomic)
            try manager.moveItem(at: model.url, to: folder.appending(path: "model"))
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
        return entry
    }

    static func restore(_ entry: TrashedModel, to documents: URL) throws -> URL {
        let folder = folder(for: entry.id)
        let destination = ImportService.uniqueDestination(for: documents.appending(path: entry.filename))
        try FileManager.default.moveItem(at: folder.appending(path: "model"), to: destination)
        try? FileManager.default.removeItem(at: folder)
        return destination
    }

    static func purge(_ entry: TrashedModel) throws {
        try FileManager.default.removeItem(at: folder(for: entry.id))
    }
}
