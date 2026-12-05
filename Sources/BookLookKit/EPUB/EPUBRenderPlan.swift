import Foundation

/// Metadata only: each spine occurrence has a stable index even when its
/// estimated scroll range is later replaced with several renderable windows.
struct EPUBRenderPlan: Sendable {
    struct Section: Sendable {
        let path: String
        let bytes: UInt64
        let oversized: Bool
    }

    let sections: [Section]
    private let firstByPath: [String: Int]
    let oversizedPaths: Set<String>

    init(package: EPUBPackage, isCancelled: () -> Bool) throws {
        var sections: [Section] = []
        var first: [String: Int] = [:]
        var oversizedPaths: Set<String> = []
        for section in package.spine {
            try checkEPUBCancellation(isCancelled)
            let path = section.resource.path
            if first[path] == nil { first[path] = sections.count }
            let oversized = section.byteCount > UInt64(EPUBChapterWindows.inlineLimit) &&
                ["application/xhtml+xml", "text/html"].contains(section.resource.mediaType.lowercased())
            if oversized { oversizedPaths.insert(path) }
            sections.append(Section(path: path, bytes: section.byteCount, oversized: oversized))
        }
        self.sections = sections
        firstByPath = first
        self.oversizedPaths = oversizedPaths
    }

    func index(for path: String) -> Int? { firstByPath[path] }
}

/// Accessed only by the handler's serial resource queue. Each chapter owns its
/// scratch directory, including partial output if cancelled; eviction drops it.
final class EPUBWindowCache: @unchecked Sendable {
    struct Entry {
        let storage: EPUBWindowStorage
        let split: EPUBChapterWindows
    }

    private let maxDiskBytes: Int
    private let maxAnchorBytes: Int
    private let retainedBytesBeforeStaging: Int
    private let stagingBudget: Int
    private var diskBytes = 0
    private var anchorBytes = 0
    private var entries: [String: Entry] = [:]
    private var recent: [String] = []

    init(retainedBytesBeforeStaging: Int = 64 << 20, maxDiskBytes: Int = 384 << 20,
         maxAnchorBytes: Int = 8 << 20, stagingBudget: Int = 192 << 20) {
        self.retainedBytesBeforeStaging = retainedBytesBeforeStaging
        self.maxDiskBytes = maxDiskBytes
        self.maxAnchorBytes = maxAnchorBytes
        self.stagingBudget = stagingBudget
    }

    func clear() { trim(diskLimit: 0, anchorLimit: 0) }

    func cachedChapter(_ path: String) -> Entry? {
        guard let entry = entries[path] else { return nil }
        recent.removeAll { $0 == path }
        recent.append(path)
        return entry
    }

    func chapter(_ path: String, source: any EPUBResourceSource,
                 isCancelled: () -> Bool) throws -> Entry {
        try checkEPUBCancellation(isCancelled)
        if let entry = cachedChapter(path) { return entry }
        // Leave space for this chapter's input and output even while staging.
        trim(diskLimit: retainedBytesBeforeStaging, anchorLimit: maxAnchorBytes)
        let storage = try EPUBWindowStorage()
        let split = try EPUBChapterWindows.make(path: path, source: source, storage: storage,
                                                diskBudget: stagingBudget, anchorBudget: maxAnchorBytes,
                                                isCancelled: isCancelled)
        try checkEPUBCancellation(isCancelled)
        trim(diskLimit: maxDiskBytes - split.outputBytes, anchorLimit: maxAnchorBytes - split.anchorBytes)
        let entry = Entry(storage: storage, split: split)
        entries[path] = entry
        recent.append(path)
        diskBytes += split.outputBytes
        anchorBytes += split.anchorBytes
        return entry
    }

    private func trim(diskLimit: Int, anchorLimit: Int) {
        while diskBytes > diskLimit || anchorBytes > anchorLimit {
            guard !recent.isEmpty, let removed = entries.removeValue(forKey: recent.removeFirst()) else { break }
            diskBytes -= removed.split.outputBytes
            anchorBytes -= removed.split.anchorBytes
        }
    }
}

/// Private scratch storage tied to the cached chapter's lifetime.
final class EPUBWindowStorage: Sendable {
    private let directory: URL
    init(parent: URL = FileManager.default.temporaryDirectory) throws {
        directory = parent.appendingPathComponent("BookLook-windows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func newFile() -> URL { directory.appendingPathComponent(UUID().uuidString) }
}

struct EPUBChapterWindows: Sendable {
    static let inlineLimit = 4 << 20
    struct Window: Sendable { let file: URL; let bodyBytes: Int }
    struct Anchor: Sendable { let part: Int; let isID: Bool }
    let windows: [Window]
    let anchorParts: [String: Anchor]
    let outputBytes: Int
    let anchorBytes: Int

    static func make(path: String, source: any EPUBResourceSource, storage: EPUBWindowStorage,
                     diskBudget: Int, anchorBudget: Int, isCancelled: () -> Bool) throws -> EPUBChapterWindows {
        let input = storage.newFile()
        defer { try? FileManager.default.removeItem(at: input) }
        guard FileManager.default.createFile(atPath: input.path, contents: nil) else {
            throw EPUBError.unreadableResource(path)
        }
        do {
            let handle = try FileHandle(forWritingTo: input)
            defer { try? handle.close() }
            // The regular read limit still applies to non-spine markup. An
            // oversized entry has a separate inflation and serialization budget.
            try source.stream(path, maxBytes: min(diskBudget, 128 << 20), isCancelled: isCancelled) {
                try handle.write(contentsOf: $0)
            }
        }
        try checkEPUBCancellation(isCancelled)
        guard let stream = InputStream(url: input) else { throw EPUBError.unreadableResource(path) }
        return try withoutActuallyEscaping(isCancelled) { shouldCancel in
            let writer = WindowWriter(path: path, storage: storage, diskBudget: min(diskBudget, 192 << 20),
                                      anchorBudget: anchorBudget, isCancelled: shouldCancel)
            let parser = XMLParser(stream: stream)
            parser.delegate = writer
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(), writer.failure == nil, writer.sawBody, !writer.windows.isEmpty else {
                throw writer.failure ?? EPUBError.unreadableResource(path)
            }
            try checkEPUBCancellation(shouldCancel)
            return EPUBChapterWindows(windows: writer.windows, anchorParts: writer.anchors,
                                      outputBytes: writer.outputBytes, anchorBytes: writer.anchorBytes)
        }
    }
}

/// Serializes independent XHTML trees without ever building the source DOM.
/// Only a bounded head, ancestor stack, and the current output window are live.
private final class WindowWriter: NSObject, XMLParserDelegate {
    private struct Element {
        let name: String
        let start: String
        var end: String { "</" + name + ">" }
    }

    private static let targetBytes = 96 << 10
    private static let targetNodes = 600
    private static let blockNames: Set<String> = ["article", "aside", "blockquote", "div", "figure", "h1", "h2", "h3", "h4", "h5",
        "h6", "hr", "li", "ol", "p", "pre", "section", "table", "ul"]
    private let path: String
    private let storage: EPUBWindowStorage
    private let isCancelled: () -> Bool
    private let diskBudget: Int
    private let anchorBudget: Int
    private var stack: [Element] = []
    private var root = "", head = "", body = "", bodyOpening = ""
    private var heading = false, inBody = false, nodes = 0, payloadBytes = 0
    private(set) var outputBytes = 0
    private(set) var anchorBytes = 0
    private(set) var sawBody = false
    private(set) var failure: Error?
    private(set) var windows: [EPUBChapterWindows.Window] = []
    private(set) var anchors: [String: EPUBChapterWindows.Anchor] = [:]

    init(path: String, storage: EPUBWindowStorage, diskBudget: Int, anchorBudget: Int, isCancelled: @escaping () -> Bool) {
        self.path = path
        self.storage = storage
        self.diskBudget = diskBudget
        self.anchorBudget = anchorBudget
        self.isCancelled = isCancelled
    }

    private func checked(_ parser: XMLParser, _ operation: () throws -> Void) {
        guard failure == nil else { return }
        do { try checkEPUBCancellation(isCancelled); try operation() }
        catch { failure = error; parser.abortParsing() }
    }

    private func start(_ name: String, _ attributes: [String: String]) throws -> Element {
        let attrs = attributes.sorted(by: { $0.key < $1.key }).map { " \($0.key)=\"\(Self.escape($0.value, attribute: true))\"" }.joined()
        guard attrs.utf8.count <= 64 << 10 else { throw EPUBError.oversizedResource(path) }
        return Element(name: name, start: "<" + name + attrs + ">")
    }

    private func normalized(_ original: [String: String], element: String) -> [String: String] {
        var attrs = original
        if attrs["id"] == nil, let id = attrs["xml:id"] { attrs["id"] = id }
        // A bare hash normally navigates the current iframe without calling
        // the WKNavigationDelegate. Point to the canonical chapter URL instead,
        // so the delegate can route the fragment to its owning window.
        if element == "a", let href = attrs["href"], href.hasPrefix("#") {
            var url = URLComponents()
            url.path = "./" + (path.split(separator: "/").last.map(String.init) ?? "")
            attrs["href"] = url.percentEncodedPath + href
        }
        return attrs
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        checked(parser) {
            guard stack.count < 64 else { throw EPUBError.oversizedResource(path) }
            let attributes = normalized(attributes, element: name)
            let element = try start(name, attributes)
            if stack.isEmpty {
                guard name == "html" else { throw EPUBError.unreadableResource(path) }
                root = element.start
                try recordAnchors(attributes, element: name)
            } else if stack.count == 1 && name == "head" && !sawBody {
                heading = true
                try appendHead(element.start)
            } else if stack.count == 1 && name == "body" && !sawBody {
                inBody = true
                sawBody = true
                bodyOpening = element.start
                try recordAnchors(attributes, element: name)
            } else if heading {
                try appendHead(element.start)
            } else if inBody {
                try advance(adding: element.start.utf8.count, preferBreak: Self.blockNames.contains(name))
                body += element.start
                nodes += 1
                payloadBytes += element.start.utf8.count
                try recordAnchors(attributes, element: name)
            }
            stack.append(element)
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        checked(parser) {
            guard let element = stack.popLast() else { throw EPUBError.unreadableResource(path) }
            if heading {
                try appendHead(element.end)
                if stack.count == 1 { heading = false }
            } else if inBody {
                if stack.count == 1 {
                    try flush(continuing: false)
                    inBody = false
                } else {
                    body += element.end
                    payloadBytes += element.end.utf8.count
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        checked(parser) { try appendText(string) }
    }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        checked(parser) {
            guard let string = String(data: data, encoding: .utf8) else { throw EPUBError.unreadableResource(path) }
            try appendText(string)
        }
    }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        checked(parser) { throw EPUBError.unreadableResource(path) }
    }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        checked(parser) { throw EPUBError.unreadableResource(path) }
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        checked(parser) { throw EPUBError.unreadableResource(path) }
        return nil
    }

    private func appendHead(_ text: String) throws {
        guard head.utf8.count + text.utf8.count <= 128 << 10 else { throw EPUBError.oversizedResource(path) }
        head += text
    }

    private func appendText(_ string: String) throws {
        guard heading || inBody else { return }
        let scalars = string.unicodeScalars
        var cursor = scalars.startIndex
        while cursor < scalars.endIndex {
            try checkEPUBCancellation(isCancelled)
            let end = scalars.index(cursor, offsetBy: 4096, limitedBy: scalars.endIndex) ?? scalars.endIndex
            let value = Self.escape(String(scalars[cursor..<end]))
            if heading { try appendHead(value) }
            else {
                try advance(adding: value.utf8.count, preferBreak: false)
                body += value
                payloadBytes += value.utf8.count
            }
            cursor = end
        }
    }

    private func advance(adding bytes: Int, preferBreak: Bool) throws {
        let soft = payloadBytes >= Self.targetBytes || nodes >= Self.targetNodes
        let hard = body.utf8.count + bytes >= 288 << 10 || nodes >= 1_000
        if payloadBytes > 0 && (hard || (soft && preferBreak)) { try flush(continuing: true) }
        guard body.utf8.count + bytes <= 384 << 10 else { throw EPUBError.oversizedResource(path) }
    }

    private func recordAnchors(_ attributes: [String: String], element: String) throws {
        for (id, isID) in [(attributes["id"] ?? attributes["xml:id"], true), (element == "a" ? attributes["name"] : nil, false)] {
            guard let id, !id.isEmpty else { continue }
            if let previous = anchors[id] {
                if previous.isID || !isID { continue }
            } else {
                anchorBytes += id.utf8.count + 96 // budget metadata as well as the string itself
                guard anchorBytes <= anchorBudget else { throw EPUBError.oversizedResource(path) }
            }
            anchors[id] = .init(part: windows.count, isID: isID)
        }
    }

    private func flush(continuing: Bool) throws {
        let ancestors = stack.dropFirst(2)
        let closed = ancestors.reversed().map(\.end).joined()
        let document = root + (head.isEmpty ? "<head></head>" : head) + bodyOpening + body + closed + "</body></html>"
        let data = Data(document.utf8)
        outputBytes += data.count
        guard data.count <= 1 << 20, outputBytes <= diskBudget else { throw EPUBError.oversizedResource(path) }
        let file = storage.newFile()
        try data.write(to: file)
        windows.append(.init(file: file, bodyBytes: max(1, payloadBytes)))
        body = continuing ? ancestors.map(\.start).joined() : ""
        nodes = 0
        payloadBytes = 0
    }

    private static func escape(_ text: String, attribute: Bool = false) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return attribute ? escaped.replacingOccurrences(of: "\"", with: "&quot;") : escaped
    }
}
