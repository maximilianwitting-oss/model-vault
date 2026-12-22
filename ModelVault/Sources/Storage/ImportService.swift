import Foundation
import UniformTypeIdentifiers

/// What happened during one import run — surfaced to the user as a banner instead of the
/// silent `try?` the library used to swallow every failure with.
struct ImportReport: Sendable {
    var imported: [URL] = []
    var duplicates: [String] = []
    /// Library files that the duplicates already match.
    var existing: [URL] = []
    var unsupported: [String] = []
    var failures: [String] = []

    var isEmpty: Bool { imported.isEmpty && duplicates.isEmpty && unsupported.isEmpty && failures.isEmpty }
    var hasProblems: Bool { !unsupported.isEmpty || !failures.isEmpty }

    mutating func merge(_ other: ImportReport) {
        imported += other.imported
        duplicates += other.duplicates
        existing += other.existing
        unsupported += other.unsupported
        failures += other.failures
    }

    var title: String {
        switch imported.count {
        case 0 where isEmpty: "Keine Modelldateien gefunden"
        case 0 where !duplicates.isEmpty && !hasProblems: "Bereits in der Bibliothek"
        case 0: "Import fehlgeschlagen"
        case 1: "1 Modell importiert"
        default: "\(imported.count) Modelle importiert"
        }
    }

    var detail: String? {
        var parts: [String] = []
        if !duplicates.isEmpty {
            parts.append(duplicates.count == 1 ? "„\(duplicates[0])“ ist schon vorhanden" : "\(duplicates.count) schon vorhanden")
        }
        if !unsupported.isEmpty {
            parts.append(unsupported.count == 1
                ? "„\(unsupported[0])“ ist kein unterstütztes 3D-Format"
                : "\(unsupported.count) Dateien nicht unterstützt")
        }
        if !failures.isEmpty {
            parts.append(failures.count == 1 ? failures[0] : "\(failures.count) Dateien konnten nicht gelesen werden")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct ImportActivity: Identifiable {
    let id: UUID
    let date: Date
    let report: ImportReport

    init(id: UUID = UUID(), date: Date = .now, report: ImportReport) {
        self.id = id
        self.date = date
        self.report = report
    }
}

/// Keeps destination name selection and copying in one operation, even when imports overlap.
actor ImportQueue {
    func run(_ urls: [URL], into documents: URL) -> ImportReport {
        ImportService.importItems(urls, into: documents)
    }
}

enum ImportError: LocalizedError {
    case invalidLink
    case httpStatus(Int)
    case notAModel

    var errorDescription: String? {
        switch self {
        case .invalidLink: "Das ist kein gültiger Link."
        case .httpStatus(let code): "Der Server hat mit Fehler \(code) geantwortet."
        case .notAModel: "Unter diesem Link liegt keine STL-, OBJ-, 3MF-, USDZ-, PLY- oder ZIP-Datei."
        }
    }
}

/// File-system side of importing: copying picked/shared/dropped files into the app's Documents
/// folder, unpacking ZIP downloads, de-duplicating, and fetching models from a web link.
/// Everything here is synchronous file I/O meant to run off the main actor.
enum ImportService {
    // MARK: Local files

    static func importItems(_ urls: [URL], into documents: URL) -> ImportReport {
        var report = ImportReport()
        for url in urls {
            report.merge(importItem(url, into: documents))
        }
        return report
    }

    private static func importItem(_ url: URL, into documents: URL) -> ImportReport {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }

        var report = ImportReport()
        // Coordinated reading makes iOS download iCloud Drive files that are only placeholders
        // on this device — a plain copy of those used to fail without any feedback.
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readableURL in
            report = importReadable(readableURL, originalName: url.lastPathComponent, into: documents)
        }
        if let coordinationError {
            report.failures.append("„\(url.lastPathComponent)“: \(coordinationError.localizedDescription)")
        }
        return report
    }

    private static func importReadable(_ url: URL, originalName: String, into documents: URL) -> ImportReport {
        var report = ImportReport()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            report.failures.append("„\(originalName)“ wurde nicht gefunden")
            return report
        }

        if isDirectory.boolValue {
            let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            while let child = enumerator?.nextObject() as? URL {
                if ImportService.isModelOrArchive(child) {
                    report.merge(importReadable(child, originalName: child.lastPathComponent, into: documents))
                }
            }
            return report
        }

        let ext = url.pathExtension.lowercased()
        if ModelDocumentTypes.archiveExtensions.contains(ext) {
            return unpackArchive(url, into: documents)
        }
        guard ModelFormat.scannableExtensions.contains(ext) else {
            report.unsupported.append(originalName)
            return report
        }
        return copyModel(from: url, fileName: originalName, into: documents)
    }

    private static func copyModel(from url: URL, fileName: String, into documents: URL) -> ImportReport {
        var report = ImportReport()
        let standardizedSource = url.standardizedFileURL.path
        let documentsPath = documents.standardizedFileURL.path

        // "Open in ModelVault" with in-place opening hands us files that may already live in
        // our own container — Documents/Inbox gets moved into place, everything else is left alone.
        if standardizedSource.hasPrefix(documentsPath + "/") {
            if standardizedSource.hasPrefix(documentsPath + "/Inbox/") {
                let destination = uniqueDestination(for: documents.appendingPathComponent(fileName))
                do {
                    try FileManager.default.moveItem(at: url, to: destination)
                    report.imported.append(destination)
                } catch {
                    report.failures.append("„\(fileName)“: \(error.localizedDescription)")
                }
            } else {
                report.imported.append(url)
            }
            return report
        }

        let target = documents.appendingPathComponent(fileName)
        let destination = uniqueDestination(for: target)
        // The same file may also be there as "Name 2", when "Name" was a different model.
        var counter = 2
        var candidate = target
        while candidate != destination {
            if isSameFile(url, candidate) {
                report.duplicates.append(candidate.deletingPathExtension().lastPathComponent)
                report.existing.append(candidate)
                return report
            }
            candidate = numbered(target, counter)
            counter += 1
        }
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            report.imported.append(destination)
        } catch {
            report.failures.append("„\(fileName)“: \(error.localizedDescription)")
        }
        return report
    }

    /// Extracts every model file from a ZIP (flattening its folders). A ZIP that is really a
    /// 3MF package with the wrong extension is kept whole as .3mf instead.
    private static func unpackArchive(_ url: URL, into documents: URL) -> ImportReport {
        var report = ImportReport()
        let archiveName = url.deletingPathExtension().lastPathComponent
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let archive = try ZipArchive(data: data)

            if archive.entries.contains(where: { $0.name.hasSuffix("3dmodel.model") }) {
                return copyModel(from: url, fileName: archiveName + ".3mf", into: documents)
            }

            let modelEntries = archive.entries.filter { entry in
                let name = entry.name
                guard !name.hasSuffix("/"), !name.hasPrefix("__MACOSX/") else { return false }
                let fileName = (name as NSString).lastPathComponent
                return !fileName.hasPrefix(".") && ModelFormat.scannableExtensions.contains((fileName as NSString).pathExtension.lowercased())
            }
            guard !modelEntries.isEmpty else {
                report.failures.append("„\(url.lastPathComponent)“ enthält keine 3D-Modelle")
                return report
            }

            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }

            for entry in modelEntries {
                let fileName = (entry.name as NSString).lastPathComponent
                do {
                    let staged = staging.appendingPathComponent(fileName)
                    try archive.extract(entry).write(to: staged)
                    report.merge(copyModel(from: staged, fileName: fileName, into: documents))
                } catch {
                    report.failures.append("„\(fileName)“ aus dem ZIP konnte nicht entpackt werden")
                }
            }
        } catch {
            report.failures.append("„\(url.lastPathComponent)“ ist kein lesbares ZIP-Archiv")
        }
        return report
    }

    static func isModelOrArchive(_ url: URL) -> Bool {
        ModelDocumentTypes.isSupported(url)
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: b.path),
              let sizeA = (try? fm.attributesOfItem(atPath: a.path))?[.size] as? NSNumber,
              let sizeB = (try? fm.attributesOfItem(atPath: b.path))?[.size] as? NSNumber,
              sizeA == sizeB else { return false }
        return fm.contentsEqual(atPath: a.path, andPath: b.path)
    }

    static func uniqueDestination(for url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        var counter = 2
        while FileManager.default.fileExists(atPath: numbered(url, counter).path) { counter += 1 }
        return numbered(url, counter)
    }

    /// "Name.stl" → "Name 2.stl"
    private static func numbered(_ url: URL, _ number: Int) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(number)")
            .appendingPathExtension(url.pathExtension)
    }

    // MARK: Drag & drop / pasteboard

    /// Copies the file payloads of drag-and-drop or pasteboard item providers into a temporary
    /// folder. The provider's file only exists during its callback, so copying is mandatory.
    static func materialize(_ providers: [NSItemProvider]) async -> [URL] {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("Incoming-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        var urls: [URL] = []
        for provider in providers {
            guard let typeID = provider.registeredTypeIdentifiers.first(where: { id in
                UTType(id).map { $0.conforms(to: .data) || $0.conforms(to: .directory) } ?? false
            }) else { continue }

            let suggestedName = provider.suggestedName
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: typeID) { tempURL, _ in
                    guard let tempURL else { continuation.resume(returning: nil); return }
                    var name = suggestedName ?? tempURL.deletingPathExtension().lastPathComponent
                    if (name as NSString).pathExtension.isEmpty {
                        let ext = tempURL.pathExtension.isEmpty
                            ? (UTType(typeID)?.preferredFilenameExtension ?? "")
                            : tempURL.pathExtension
                        if !ext.isEmpty { name += "." + ext }
                    }
                    let destination = uniqueDestination(for: staging.appendingPathComponent(name))
                    do {
                        try FileManager.default.copyItem(at: tempURL, to: destination)
                        continuation.resume(returning: destination)
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let url { urls.append(url) }
        }
        return urls
    }

    // MARK: Web links

    /// Downloads a model (or ZIP of models) from a direct link into a temporary file whose
    /// name carries the right extension, sniffing the content when the URL/server gives none.
    static func download(_ remote: URL) async throws -> URL {
        guard let scheme = remote.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw ImportError.invalidLink
        }
        let (tempURL, response) = try await URLSession.shared.download(from: remote)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImportError.httpStatus(http.statusCode)
        }

        var name = response.suggestedFilename ?? remote.lastPathComponent
        if name.isEmpty || name == "/" { name = "Download" }
        var ext = (name as NSString).pathExtension.lowercased()
        if !ModelFormat.scannableExtensions.contains(ext) && !ModelDocumentTypes.archiveExtensions.contains(ext) {
            ext = sniffExtension(of: tempURL) ?? ""
            guard !ext.isEmpty else { throw ImportError.notAModel }
            name = (name as NSString).deletingPathExtension + "." + ext
        }

        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("Download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let destination = staging.appendingPathComponent(name)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    private static func sniffExtension(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512)) ?? Data()
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return "zip" }
        let text = String(decoding: head, as: UTF8.self).lowercased()
        if text.hasPrefix("solid") && text.contains("facet") { return "stl" }
        if text.hasPrefix("ply") { return "ply" }
        if text.contains("\nv ") || text.hasPrefix("v ") || text.contains("\nf ") { return "obj" }
        // Binary STL: 80-byte header + triangle count that exactly predicts the file size.
        if head.count >= 84,
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber {
            let count = head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }
            if count > 0, 84 + Int(count) * 50 == size.intValue { return "stl" }
        }
        return nil
    }
}
