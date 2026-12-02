import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Stores already-rendered sidebar thumbnails for one preview. Never opens a book
/// or requests rendering. The private directory is created lazily on the first write.
actor EPUBThumbnailDiskCache {
    private struct Entry {
        let url: URL
        let bytes: Int
    }

    private let parent: URL
    private let maxEntries: Int
    private let maxBytes: Int
    private var directory: URL?
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var bytes = 0
    private var closed = false

    init(parent: URL = FileManager.default.temporaryDirectory, maxEntries: Int = 256, maxBytes: Int = 8 << 20) {
        self.parent = parent
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func read(_ keys: [String]) -> [String: CGImage] {
        var images: [String: CGImage] = [:]
        for key in keys {
            guard let entry = entries[key] else { continue }
            guard let source = CGImageSourceCreateWithURL(entry.url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                remove(key)
                continue
            }
            touch(key)
            images[key] = image
        }
        return images
    }

    func store(_ image: CGImage, for key: String) {
        guard !closed, entries[key] == nil, maxEntries > 0,
              image.width <= 256, image.height <= 512 else { return }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder), data.length <= maxBytes else { return }

        while entries.count >= maxEntries || data.length > maxBytes - bytes {
            guard let oldest = order.first else { return }
            remove(oldest)
            if closed { return }
        }

        do {
            if directory == nil {
                let location = parent.appendingPathComponent("BookLook-thumbnails-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                directory = location
            }
            guard let directory else { return }
            let file = directory.appendingPathComponent("\(UUID().uuidString).png")
            try (data as Data).write(to: file, options: .atomic)
            entries[key] = Entry(url: file, bytes: data.length)
            bytes += data.length
            touch(key)
        } catch {
            // Disk caching is optional; keep the memory cache and reading UI live.
            close()
        }
    }

    func close() {
        closed = true
        if let directory {
            if (try? FileManager.default.removeItem(at: directory)) != nil { self.directory = nil }
        }
        entries.removeAll()
        order.removeAll()
        bytes = 0
    }

    private func touch(_ key: String) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }

    private func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        bytes -= entry.bytes
        order.removeAll { $0 == key }
        do {
            try FileManager.default.removeItem(at: entry.url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Keep going if an external cleaner already removed it.
        } catch {
            close()
        }
    }
}
