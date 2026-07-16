import Foundation
import UIKit
import CryptoKit

/// Disk-backed cache of rendered model thumbnails, keyed by a stable hash of file path +
/// modification date so a replaced/changed file automatically invalidates its stale thumbnail.
final class ThumbnailCache {
    private let cacheDirectory: URL
    private var memoryCache: [String: UIImage] = [:]
    private let lock = NSLock()

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = caches.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func cachedImage(for model: ModelFile) -> UIImage? {
        let key = cacheKey(for: model)

        lock.lock()
        let inMemory = memoryCache[key]
        lock.unlock()
        if let inMemory { return inMemory }

        let fileURL = fileURL(for: key)
        guard let data = try? Data(contentsOf: fileURL), let image = UIImage(data: data) else {
            return nil
        }
        lock.lock()
        memoryCache[key] = image
        lock.unlock()
        return image
    }

    func store(_ image: UIImage, for model: ModelFile) {
        let key = cacheKey(for: model)
        lock.lock()
        memoryCache[key] = image
        lock.unlock()

        guard let data = image.pngData() else { return }
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    func invalidate(for model: ModelFile) {
        let key = cacheKey(for: model)
        lock.lock()
        memoryCache.removeValue(forKey: key)
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    private func fileURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent(key).appendingPathExtension("png")
    }

    private func cacheKey(for model: ModelFile) -> String {
        let raw = model.id + "|" + String(model.modifiedDate.timeIntervalSince1970)
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
