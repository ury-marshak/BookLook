import Darwin
import Foundation
import ZIPFoundation

protocol EPUBResourceSource: Sendable {
    /// Paths are decoded package-relative names, not URL strings.
    func byteCount(for path: String) throws -> UInt64
    func stream(_ path: String, maxBytes: Int, isCancelled: () -> Bool, consume: (Data) throws -> Void) throws
    func readIsolated(_ path: String, maxBytes: Int, isCancelled: () -> Bool) throws -> Data
}

extension EPUBResourceSource {
    func read(_ path: String, maxBytes: Int, isCancelled: () -> Bool) throws -> Data {
        var result = Data()
        try stream(path, maxBytes: maxBytes, isCancelled: isCancelled) { result.append($0) }
        return result
    }

    // Directory entries already have a fresh descriptor on every read.
    func readIsolated(_ path: String, maxBytes: Int, isCancelled: () -> Bool) throws -> Data {
        try read(path, maxBytes: maxBytes, isCancelled: isCancelled)
    }
}

enum EPUBError: LocalizedError, Equatable {
    case unreadablePackage
    case invalidPath(String)
    case missingResource(String)
    case unreadableResource(String)
    case oversizedResource(String)
    case malformedXML(String)
    case invalidSpine

    var errorDescription: String? {
        switch self {
        case .unreadablePackage: return "The EPUB is not a readable ZIP archive or directory package."
        case .invalidPath(let path): return "The EPUB resource path is not local to the book: \(path)."
        case .missingResource(let path): return "The EPUB resource is missing: \(path)."
        case .unreadableResource(let path): return "The EPUB resource is not readable: \(path)."
        case .oversizedResource(let path): return "The EPUB resource exceeds the read limit: \(path)."
        case .malformedXML(let path): return "The EPUB metadata is malformed: \(path)."
        case .invalidSpine: return "The EPUB has no usable reading order."
        }
    }
}

struct EPUBTarget: Sendable, Equatable {
    let path: String
    let fragment: String?

    static func resolve(_ reference: String, relativeTo path: String) throws -> EPUBTarget {
        let base = try EPUBPath.components(path)
        let parts = reference.unicodeScalars.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.first.map { String($0.prefix(while: { $0 != "?" })) } ?? ""
        let fragment: String?
        if parts.count == 2 {
            guard let decoded = String(parts[1]).removingPercentEncoding, !EPUBPath.hasControls(decoded) else {
                throw EPUBError.invalidPath(reference)
            }
            fragment = decoded.isEmpty ? nil : decoded
        } else {
            fragment = nil
        }
        if rawPath.isEmpty { return EPUBTarget(path: path, fragment: fragment) }

        let segments = rawPath.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
        var resolved = Array(base.dropLast())
        for segment in segments {
            guard let decoded = String(segment).removingPercentEncoding, EPUBPath.isComponent(decoded) else {
                throw EPUBError.invalidPath(reference)
            }
            switch decoded {
            case ".": continue
            case "..":
                guard !resolved.isEmpty else { throw EPUBError.invalidPath(reference) }
                resolved.removeLast()
            default: resolved.append(decoded)
            }
        }
        guard !resolved.isEmpty else { throw EPUBError.invalidPath(reference) }
        return EPUBTarget(path: resolved.joined(separator: "/"), fragment: fragment)
    }
}

private enum EPUBPath {
    static func hasControls(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    static func isComponent(_ value: String) -> Bool {
        // Use scalars: an ASCII separator followed by a combining mark is still
        // a separator to the filesystem, even if Swift treats it as one Character.
        !value.isEmpty && !value.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0 == ":" }
            && !hasControls(value)
    }

    static func components(_ path: String) throws -> [String] {
        let parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ isComponent($0) && $0 != "." && $0 != ".." }) else {
            throw EPUBError.invalidPath(path)
        }
        return parts
    }
}

func openEPUBSource(_ url: URL, isCancelled: () -> Bool) throws -> any EPUBResourceSource {
    try checkEPUBCancellation(isCancelled)
    guard url.isFileURL else { throw EPUBError.unreadablePackage }
    let kind = try url.withUnsafeFileSystemRepresentation { path in
        var info = stat()
        guard let path, lstat(path, &info) == 0 else { throw EPUBError.unreadablePackage }
        return info.st_mode & S_IFMT
    }
    switch kind {
    case S_IFDIR: return try EPUBDirectorySource(url)
    case S_IFREG: return try EPUBZIPSource(url, isCancelled: isCancelled)
    default: throw EPUBError.unreadablePackage
    }
}

func checkEPUBCancellation(_ isCancelled: () -> Bool) throws {
    if isCancelled() { throw CancellationError() }
}

private let readChunkSize = 32 * 1024

private final class EPUBDirectorySource: EPUBResourceSource {
    private let root: Int32

    init(_ url: URL) throws {
        root = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard root >= 0 else { throw EPUBError.unreadablePackage }
    }

    deinit { Darwin.close(root) }

    private func withFile<T>(_ path: String, _ body: (Int32, UInt64) throws -> T) throws -> T {
        let components = try EPUBPath.components(path)
        // Walk relative to open descriptors: a symlink or a rename between components cannot
        // redirect a subsequent path lookup through a substituted directory entry.
        var file = root
        defer { if file != root { Darwin.close(file) } }
        for (index, component) in components.enumerated() {
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            let next = openat(file, component, flags | (index < components.count - 1 ? O_DIRECTORY : 0))
            guard next >= 0 else {
                if errno == ENOENT { throw EPUBError.missingResource(path) }
                throw EPUBError.unreadableResource(path)
            }
            if file != root { Darwin.close(file) }
            file = next
        }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw EPUBError.unreadableResource(path)
        }
        return try body(file, UInt64(info.st_size))
    }

    func byteCount(for path: String) throws -> UInt64 {
        try withFile(path) { _, size in size }
    }

    func stream(_ path: String, maxBytes: Int, isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        try checkEPUBCancellation(isCancelled)
        try withFile(path) { file, size in
            guard maxBytes >= 0, size <= UInt64(maxBytes) else { throw EPUBError.oversizedResource(path) }
            var remaining = maxBytes
            var buffer = [UInt8](repeating: 0, count: readChunkSize)
            while true {
                try checkEPUBCancellation(isCancelled)
                // Read at most one byte beyond the limit, to detect growth after fstat.
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(file, $0.baseAddress, remaining < readChunkSize ? remaining + 1 : readChunkSize)
                }
                if count == 0 { return }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw EPUBError.unreadableResource(path) }
                guard count <= remaining else { throw EPUBError.oversizedResource(path) }
                remaining -= count
                try consume(Data(buffer.prefix(count)))
            }
        }
    }
}

private final class EPUBZIPSource: EPUBResourceSource, @unchecked Sendable {
    // Archive shares a seekable file handle across reads. Only extract under this lock;
    // the indexed Entry values and its path sets are immutable after initialization.
    private let archive: Archive
    private let lock = NSLock()
    private let files: [String: Entry]
    private let symlinks: Set<String>
    private let url: URL
    private let identity: FileIdentity

    init(_ url: URL, isCancelled: () -> Bool) throws {
        self.url = url
        // Bind the index to a validated regular-file descriptor; never retry
        // a failed validation by reopening the unverified path in ZIPFoundation.
        let (boundArchive, boundIdentity) = try Self.withArchive(url, isCancelled: isCancelled) { archive, fd, identity in
            guard FileIdentity(fd) == identity else { throw EPUBError.unreadablePackage }
            return (archive, identity)
        }
        archive = boundArchive
        identity = boundIdentity
        var files: [String: Entry] = [:]
        var symlinks: Set<String> = []
        for entry in archive {
            try checkEPUBCancellation(isCancelled)
            let path = entry.path
            switch entry.type {
            case .file:
                guard (try? EPUBPath.components(path)) != nil else { continue }
                guard files.updateValue(entry, forKey: path) == nil else { throw EPUBError.unreadablePackage }
            case .symlink:
                let link = path.hasSuffix("/") ? String(path.dropLast()) : path
                if (try? EPUBPath.components(link)) != nil { symlinks.insert(link) }
            case .directory: break
            }
        }
        self.files = files
        self.symlinks = symlinks
    }

    private func entry(for path: String) throws -> Entry {
        let components = try EPUBPath.components(path)
        if !symlinks.isEmpty {
            var prefix = ""
            for component in components {
                prefix += prefix.isEmpty ? component : "/" + component
                guard !symlinks.contains(prefix) else { throw EPUBError.unreadableResource(path) }
            }
        }
        guard let entry = files[path] else { throw EPUBError.missingResource(path) }
        return entry
    }

    func byteCount(for path: String) throws -> UInt64 { try entry(for: path).uncompressedSize }

    func stream(_ path: String, maxBytes: Int, isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        try checkEPUBCancellation(isCancelled)
        let entry = try entry(for: path)
        try Self.validate(entry, path: path, maxBytes: maxBytes)
        lock.lock()
        defer { lock.unlock() }
        try Self.extract(entry, path: path, from: archive, maxBytes: maxBytes, isCancelled: isCancelled, consume: consume)
    }

    func readIsolated(_ path: String, maxBytes: Int, isCancelled: () -> Bool) throws -> Data {
        try checkEPUBCancellation(isCancelled)
        let entry = try entry(for: path)
        try Self.validate(entry, path: path, maxBytes: maxBytes)
        // Bound input even if a malformed entry claims it expands to very little.
        guard entry.compressedSize <= UInt64(maxBytes) + 65_536 else {
            throw EPUBError.oversizedResource(path)
        }
        return try Self.withArchive(url, matching: identity, isCancelled: isCancelled) { archive, fd, _ in
            var data = Data()
            try Self.extract(entry, path: path, from: archive, maxBytes: maxBytes, isCancelled: isCancelled) { data.append($0) }
            guard FileIdentity(fd) == identity else { throw EPUBError.unreadableResource(path) }
            return data
        }
    }

    private struct FileIdentity: Equatable {
        let device: dev_t, inode: ino_t, size: off_t
        let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int

        init?(_ fd: Int32) {
            var info = stat()
            guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            (device, inode, size) = (info.st_dev, info.st_ino, info.st_size)
            (modifiedSeconds, modifiedNanos) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
            (changedSeconds, changedNanos) = (info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
        }
    }

    private static func withArchive<T>(_ url: URL, matching expected: FileIdentity? = nil,
                                       isCancelled: () -> Bool,
                                       _ body: (Archive, Int32, FileIdentity) throws -> T) throws -> T {
        try checkEPUBCancellation(isCancelled)
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) } ?? -1
        }
        guard fd >= 0 else { throw EPUBError.unreadablePackage }
        defer { Darwin.close(fd) }
        guard let identity = FileIdentity(fd), expected == nil || expected == identity else {
            throw EPUBError.unreadablePackage
        }
        if expected != nil {
            // ZIPFoundation tolerates trailing data by scanning beyond the normal
            // ZIP comment window. Never start that extra scan for a size hint.
            guard hasFooterInZIPCommentWindow(fd, size: identity.size), FileIdentity(fd) == identity else {
                throw EPUBError.unreadablePackage
            }
        }
        try checkEPUBCancellation(isCancelled)
        // Only reads the ZIP footer; no second entry enumeration. Each original
        // open (one per Archive) gives an independent seek position.
        guard let archive = try? Archive(url: URL(fileURLWithPath: "/dev/fd/\(fd)"), accessMode: .read) else {
            throw EPUBError.unreadablePackage
        }
        return try body(archive, fd, identity)
    }

    private static func hasFooterInZIPCommentWindow(_ fd: Int32, size: off_t) -> Bool {
        let footerSize = 22
        let tailSize = Int(min(size, off_t(footerSize + Int(UInt16.max))))
        guard tailSize >= footerSize else { return false }
        var tail = Data(count: tailSize)
        let count = tail.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, size - off_t(tailSize)) }
        guard count == tailSize else { return false }
        // Keep 22 bytes for the minimum footer, including its signature.
        let searchEnd = tailSize - footerSize + 4
        return tail.range(of: Data([0x50, 0x4b, 0x05, 0x06]), in: 0..<searchEnd) != nil
    }

    private static func validate(_ entry: Entry, path: String, maxBytes: Int) throws {
        guard maxBytes >= 0, entry.uncompressedSize <= UInt64(maxBytes) else { throw EPUBError.oversizedResource(path) }
        if !entry.isCompressed, entry.compressedSize != entry.uncompressedSize { throw EPUBError.unreadableResource(path) }
    }

    private static func extract(_ entry: Entry, path: String, from archive: Archive, maxBytes: Int,
                                isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        try checkEPUBCancellation(isCancelled)
        var total = 0
        var consumerError: Error?
        let checksum: CRC32
        do {
            checksum = try archive.extract(entry, bufferSize: readChunkSize) { chunk in
                try checkEPUBCancellation(isCancelled)
                guard chunk.count <= maxBytes - total else { throw EPUBError.oversizedResource(path) }
                total += chunk.count
                do { try consume(chunk) } catch { consumerError = error; throw error }
            }
        } catch let error as EPUBError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw consumerError ?? EPUBError.unreadableResource(path) }
        try checkEPUBCancellation(isCancelled)
        guard total == entry.uncompressedSize, checksum == entry.checksum else { throw EPUBError.unreadableResource(path) }
    }
}
