import Foundation
import Compression

struct ZipEntry {
    let name: String
    let compressionMethod: UInt16
    let compressedSize: UInt32
    let uncompressedSize: UInt32
    let localHeaderOffset: UInt32
}

enum ZipArchiveError: Error {
    case notAZipFile
    case entryNotFound(String)
    case decompressionFailed
    case corruptEntry
}

/// Minimal read-only ZIP reader (STORED + DEFLATE only, no external dependency) — just enough
/// to pull the `3D/3dmodel.model` XML entry out of a .3mf (OPC/ZIP) container, and to unpack
/// the model files from the ZIP downloads model sites like Printables or Thingiverse hand out.
struct ZipArchive {
    let entries: [ZipEntry]
    private let data: Data

    init(data: Data) throws {
        self.data = data
        self.entries = try ZipArchive.readCentralDirectory(data: data)
    }

    func data(for entryName: String) throws -> Data {
        guard let entry = entries.first(where: { $0.name == entryName }) else {
            throw ZipArchiveError.entryNotFound(entryName)
        }
        return try extract(entry)
    }

    func extract(_ entry: ZipEntry) throws -> Data {
        let localOffset = Int(entry.localHeaderOffset)
        guard localOffset + 30 <= data.count else { throw ZipArchiveError.corruptEntry }

        let nameLen = Int(data.mv_readUInt16(at: localOffset + 26))
        let extraLen = Int(data.mv_readUInt16(at: localOffset + 28))
        let dataStart = localOffset + 30 + nameLen + extraLen
        let dataEnd = dataStart + Int(entry.compressedSize)
        guard dataStart <= dataEnd, dataEnd <= data.count else { throw ZipArchiveError.corruptEntry }
        let compressed = data.subdata(in: dataStart..<dataEnd)

        switch entry.compressionMethod {
        case 0:
            return compressed
        case 8:
            return try ZipArchive.inflate(compressed, uncompressedSize: Int(entry.uncompressedSize))
        default:
            throw ZipArchiveError.decompressionFailed
        }
    }

    /// Apple's Compression framework `COMPRESSION_ZLIB` algorithm operates on raw DEFLATE
    /// streams (no zlib/gzip header) — exactly what ZIP's compression method 8 stores.
    private static func inflate(_ compressed: Data, uncompressedSize: Int) throws -> Data {
        guard uncompressedSize > 0 else { return Data() }
        // A corrupt size field shouldn't be able to force a multi-gigabyte allocation attempt.
        guard uncompressedSize <= 512_000_000 else { throw ZipArchiveError.corruptEntry }
        var destination = Data(count: uncompressedSize)
        let writtenCount: Int = try destination.withUnsafeMutableBytes { dstRaw in
            try compressed.withUnsafeBytes { srcRaw in
                guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                    throw ZipArchiveError.decompressionFailed
                }
                let count = compression_decode_buffer(dst, uncompressedSize, src, compressed.count, nil, COMPRESSION_ZLIB)
                guard count > 0 else { throw ZipArchiveError.decompressionFailed }
                return count
            }
        }
        if writtenCount < uncompressedSize {
            destination.removeSubrange(writtenCount..<destination.count)
        }
        return destination
    }

    private static func readCentralDirectory(data: Data) throws -> [ZipEntry] {
        guard let eocdOffset = findEOCD(in: data) else { throw ZipArchiveError.notAZipFile }
        let centralDirSize = Int(data.mv_readUInt32(at: eocdOffset + 12))
        let centralDirOffset = Int(data.mv_readUInt32(at: eocdOffset + 16))

        var entries: [ZipEntry] = []
        var cursor = centralDirOffset
        let centralDirEnd = centralDirOffset + centralDirSize
        while cursor + 46 <= centralDirEnd, cursor + 46 <= data.count {
            guard data.mv_readUInt32(at: cursor) == 0x02014b50 else { break }

            let compressionMethod = data.mv_readUInt16(at: cursor + 10)
            let compressedSize = data.mv_readUInt32(at: cursor + 20)
            let uncompressedSize = data.mv_readUInt32(at: cursor + 24)
            let nameLen = Int(data.mv_readUInt16(at: cursor + 28))
            let extraLen = Int(data.mv_readUInt16(at: cursor + 30))
            let commentLen = Int(data.mv_readUInt16(at: cursor + 32))
            let localHeaderOffset = data.mv_readUInt32(at: cursor + 42)

            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else { break }
            let name = String(data: data.subdata(in: nameStart..<(nameStart + nameLen)), encoding: .utf8) ?? ""

            entries.append(ZipEntry(
                name: name,
                compressionMethod: compressionMethod,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localHeaderOffset
            ))

            cursor = nameStart + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let searchWindow = min(data.count, 22 + 65536)
        let lowerBound = data.count - searchWindow

        var offset = data.count - 22
        while offset >= lowerBound {
            if data.mv_readUInt32(at: offset) == 0x06054b50 {
                return offset
            }
            offset -= 1
        }
        return nil
    }
}

private extension Data {
    func mv_readUInt16(at offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | (UInt16(self[startIndex + offset + 1]) << 8)
    }

    func mv_readUInt32(at offset: Int) -> UInt32 {
        UInt32(self[startIndex + offset])
            | (UInt32(self[startIndex + offset + 1]) << 8)
            | (UInt32(self[startIndex + offset + 2]) << 16)
            | (UInt32(self[startIndex + offset + 3]) << 24)
    }
}
