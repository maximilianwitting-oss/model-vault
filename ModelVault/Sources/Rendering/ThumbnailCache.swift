import Foundation
import UIKit
import CryptoKit

/// Disk-backed cache of rendered model thumbnails, keyed by a stable hash of file path +
/// modification date so a replaced/changed file automatically invalidates its stale thumbnail.
final class ThumbnailCache: @unchecked Sendable {
    private let cacheDirectory: URL
    private var memoryCache: [String: UIImage] = [:]
    private var memoryOrder: [String] = []
    private let lock = NSLock()
    /// Keeps memory flat in big libraries; older thumbnails are reloaded from disk on demand.
    private let memoryLimit = 300
    private static let renderVersion = "3"

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = caches.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func cachedImage(for model: ModelFile, paint: ModelPaint) -> UIImage? {
        let key = cacheKey(for: model, paint: paint)

        lock.lock()
        let inMemory = memoryCache[key]
        lock.unlock()
        if let inMemory { return inMemory }

        let fileURL = fileURL(for: key)
        guard let data = try? Data(contentsOf: fileURL), let image = UIImage(data: data) else {
            return nil
        }
        remember(image, for: key)
        return image
    }

    func store(_ image: UIImage, for model: ModelFile, paint: ModelPaint) {
        let key = cacheKey(for: model, paint: paint)
        remember(image, for: key)

        guard let data = image.pngData() else { return }
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    func invalidate(for model: ModelFile, paint: ModelPaint) {
        let key = cacheKey(for: model, paint: paint)
        lock.lock()
        memoryCache.removeValue(forKey: key)
        // Without this the key was queued twice after a re-render and evicted too early.
        memoryOrder.removeAll { $0 == key }
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    func removeAll() {
        lock.lock()
        memoryCache.removeAll()
        memoryOrder.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func diskSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func remember(_ image: UIImage, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if memoryCache.updateValue(image, forKey: key) == nil {
            memoryOrder.append(key)
        }
        if memoryOrder.count > memoryLimit {
            let evicted = memoryOrder.removeFirst()
            memoryCache.removeValue(forKey: evicted)
        }
    }

    private func fileURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent(key).appendingPathExtension("png")
    }

    private func cacheKey(for model: ModelFile, paint: ModelPaint) -> String {
        // Bump `renderVersion` when the thumbnail framing changes so old images are replaced.
        let raw = model.id + "|" + String(model.modifiedDate.timeIntervalSince1970) + "|" + paint.cacheKey + "|" + Self.renderVersion
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
