import Foundation
import zlib

/// Writes a standard ZIP with stored entries. File data moves through a bounded buffer.
enum ZIPExportWriter {
    enum ArchiveError: LocalizedError {
        case empty, sizeLimit, cannotCreate

        var errorDescription: String? {
            switch self {
            case .empty: "Es sind keine exportierten Dateien verfügbar."
            case .sizeLimit: "Die Dateien überschreiten die Größenbegrenzung für ein ZIP-Archiv. Teile sie einzeln oder in kleineren Gruppen."
            case .cannotCreate: "Das ZIP-Archiv konnte nicht erstellt werden."
            }
        }
    }

    private struct Entry {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
        let timestamp: Timestamp
    }

    private struct Timestamp {
        let date: UInt16
        let time: UInt16

        init(_ value: Date) {
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: value)
            let year = min(max(parts.year ?? 1980, 1980), 2107) - 1980
            date = UInt16(year << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
            time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        }
    }

    private static let flags: UInt16 = 0x0808  // UTF-8 name and trailing data descriptor
    private static let limit = UInt64(UInt32.max) - 1

    static func makeArchive(from files: [URL]) throws -> URL {
        guard !files.isEmpty else { throw ArchiveError.empty }
        guard files.count < Int(UInt16.max) else { throw ArchiveError.sizeLimit }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("BatchZIP-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("ModelVault-Export.zip")
        do {
            guard fm.createFile(atPath: archive.path, contents: nil) else { throw ArchiveError.cannotCreate }
            let output = try FileHandle(forWritingTo: archive)
            defer { try? output.close() }
            try write(files, to: output)
            return archive
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func write(_ files: [URL], to output: FileHandle) throws {
        var entries: [Entry] = []
        var names: Set<String> = []
        for file in files {
            let name = uniqueName(for: file, names: &names)
            let bytes = Data(name.utf8)
            let offset = try output.offset()
            guard bytes.count <= Int(UInt16.max), offset + 30 + UInt64(bytes.count) <= limit else {
                throw ArchiveError.sizeLimit
            }

            let timestamp = Timestamp(.now)
            var header = Data()
            header.appendLE(UInt32(0x04034b50))
            header.appendLE(UInt16(20))
            appendCommonFields(to: &header, crc: 0, size: 0, nameLength: bytes.count, timestamp: timestamp)
            header.append(bytes)
            try output.write(contentsOf: header)

            let entry = try stream(file, name: bytes, offset: UInt32(offset), timestamp: timestamp, into: output)
            entries.append(entry)
        }

        let directoryOffset = try output.offset()
        var directory = Data()
        for entry in entries {
            directory.appendLE(UInt32(0x02014b50))
            directory.appendLE(UInt16(20))
            directory.appendLE(UInt16(20))
            appendCommonFields(to: &directory, crc: entry.crc, size: entry.size, nameLength: entry.name.count, timestamp: entry.timestamp)
            directory.appendLE(UInt16(0)) // comment length
            directory.appendLE(UInt16(0)) // disk number
            directory.appendLE(UInt16(0)) // internal attributes
            directory.appendLE(UInt32(0)) // external attributes
            directory.appendLE(entry.offset)
            directory.append(entry.name)
        }
        guard directoryOffset + UInt64(directory.count) + 22 <= limit else { throw ArchiveError.sizeLimit }
        try output.write(contentsOf: directory)

        var end = Data()
        end.appendLE(UInt32(0x06054b50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(directory.count))
        end.appendLE(UInt32(directoryOffset))
        end.appendLE(UInt16(0))
        try output.write(contentsOf: end)
    }

    private static func stream(_ file: URL, name: Data, offset: UInt32, timestamp: Timestamp, into output: FileHandle) throws -> Entry {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let available = limit - (try output.offset())
        var size: UInt64 = 0
        var crc: uLong = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            size += UInt64(chunk.count)
            guard size + 16 <= available else { throw ArchiveError.sizeLimit }
            crc = chunk.withUnsafeBytes { buffer in
                crc32(crc, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count))
            }
            try output.write(contentsOf: chunk)
        }
        guard size + 16 <= available else { throw ArchiveError.sizeLimit }
        let entry = Entry(name: name, crc: UInt32(crc), size: UInt32(size), offset: offset, timestamp: timestamp)
        var descriptor = Data()
        descriptor.appendLE(UInt32(0x08074b50))
        descriptor.appendLE(entry.crc)
        descriptor.appendLE(entry.size)
        descriptor.appendLE(entry.size)
        try output.write(contentsOf: descriptor)
        return entry
    }

    private static func appendCommonFields(to data: inout Data, crc: UInt32, size: UInt32, nameLength: Int, timestamp: Timestamp) {
        data.appendLE(flags)
        data.appendLE(UInt16(0)) // Stored
        data.appendLE(timestamp.time)
        data.appendLE(timestamp.date)
        data.appendLE(crc)
        data.appendLE(size)
        data.appendLE(size)
        data.appendLE(UInt16(nameLength))
        data.appendLE(UInt16(0)) // extra field length
    }

    private static func uniqueName(for file: URL, names: inout Set<String>) -> String {
        let stem = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "\\", with: "_")
        let ext = file.pathExtension.replacingOccurrences(of: "\\", with: "_")
        let suffix = ext.isEmpty ? "" : "." + ext
        var candidate = stem + suffix
        var number = 2
        while !names.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            candidate = stem + " \(number)" + suffix
            number += 1
        }
        return candidate
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ number: T) {
        var value = number.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
