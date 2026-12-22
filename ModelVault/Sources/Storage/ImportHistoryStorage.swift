import Foundation

enum ImportHistoryStorage {
    private static let file = URL.applicationSupportDirectory.appending(path: "ImportHistory.json")

    private struct Record: Codable {
        let id: UUID
        let date: Date
        let imported: [String]
        let duplicates: [String]
        let existing: [String]
        let unsupported: [String]
        let failures: [String]

        init(_ activity: ImportActivity, documents: URL) {
            id = activity.id
            date = activity.date
            let prefix = documents.standardizedFileURL.path + "/"
            func relativePath(_ url: URL) -> String? {
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { return nil }
                return String(path.dropFirst(prefix.count))
            }
            imported = activity.report.imported.compactMap(relativePath)
            duplicates = activity.report.duplicates
            existing = activity.report.existing.compactMap(relativePath)
            unsupported = activity.report.unsupported
            failures = activity.report.failures
        }

        func activity(in documents: URL) -> ImportActivity {
            let prefix = documents.standardizedFileURL.path + "/"
            func url(_ path: String) -> URL? {
                let candidate = documents.appendingPathComponent(path).standardizedFileURL
                return candidate.path.hasPrefix(prefix) ? candidate : nil
            }
            return ImportActivity(id: id, date: date, report: ImportReport(
                imported: imported.compactMap(url), duplicates: duplicates,
                existing: existing.compactMap(url), unsupported: unsupported, failures: failures
            ))
        }
    }

    static func load(documents: URL) -> [ImportActivity] {
        guard let data = try? Data(contentsOf: file),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return [] }
        return records.prefix(20).map { $0.activity(in: documents) }
    }

    static func save(_ history: [ImportActivity], documents: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let records = history.prefix(20).map { Record($0, documents: documents) }
        try JSONEncoder().encode(records).write(to: file, options: .atomic)
    }
}
