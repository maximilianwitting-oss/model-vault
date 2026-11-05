import Foundation

/// Stores editable CAD designs as JSON in Application Support — outside Documents, so they
/// don't show up as clutter in the Files app or get picked up by the library scan. A model
/// references its design through `ModelMeta.designID`.
enum CADDesignStore {
    private static var directory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Designs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    static func save(_ design: CADDesign, id: UUID) throws {
        let data = try JSONEncoder().encode(design)
        try data.write(to: fileURL(for: id), options: .atomic)
    }

    static func load(_ id: UUID) -> CADDesign? {
        guard let data = try? Data(contentsOf: fileURL(for: id)),
              let design = try? JSONDecoder().decode(CADDesign.self, from: data),
              design.version <= CADDesign.currentVersion else { return nil }
        return design
    }

    static func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: id).path)
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: id))
    }

    /// Copies a design so a duplicated model can be edited without changing the original's.
    static func duplicate(_ id: UUID) -> UUID? {
        let newID = UUID()
        do {
            try FileManager.default.copyItem(at: fileURL(for: id), to: fileURL(for: newID))
            return newID
        } catch {
            return nil
        }
    }
}
