import Foundation

struct EPUBResource: Sendable, Equatable {
    let path: String
    let mediaType: String
}

struct EPUBSection: Sendable, Equatable {
    let resource: EPUBResource
    let byteCount: UInt64
}

struct EPUBTOCEntry: Sendable, Equatable {
    let title: String
    let target: EPUBTarget?
    let children: [EPUBTOCEntry]
}

struct EPUBPackage: Sendable {
    let source: any EPUBResourceSource
    let title: String
    let author: String?
    let spine: [EPUBSection]
    let toc: [EPUBTOCEntry]
    let manifest: [String: EPUBResource]
    let cover: EPUBResource?

    static func open(_ url: URL, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> EPUBPackage {
        let source = try openEPUBSource(url, isCancelled: isCancelled)
        let containerPath = "META-INF/container.xml"
        let container = try EPUBXML.parse(containerPath, from: source, isCancelled: isCancelled)
        let rootfiles = container.child("rootfiles")?.elements("rootfile") ?? []
        guard container.name == "container", let rootfile = rootfiles.first(where: {
            $0.attributes["media-type"] == "application/oebps-package+xml"
        }) ?? rootfiles.first(where: { $0.attributes["media-type"] == nil }),
              let fullPath = rootfile.attributes["full-path"], !fullPath.isEmpty else {
            throw EPUBError.malformedXML(containerPath)
        }
        // Container rootfile paths start at the package root, not at META-INF.
        let opfPath = try EPUBTarget.resolve(fullPath, relativeTo: "container.xml").path
        let opf = try EPUBXML.parse(opfPath, from: source, isCancelled: isCancelled)
        guard opf.name == "package", let manifestNode = opf.child("manifest") else {
            throw EPUBError.malformedXML(opfPath)
        }
        guard let spineNode = opf.child("spine") else { throw EPUBError.invalidSpine }

        var itemsByID: [String: EPUBResource] = [:]
        var manifest: [String: EPUBResource] = [:]
        var ids: Set<String> = []
        var nav: EPUBResource?
        var ncx: EPUBResource?
        var coverImage: EPUBResource?
        var namedCover: EPUBResource?
        for item in manifestNode.elements("item") {
            try checkEPUBCancellation(isCancelled)
            guard let id = item.attributes["id"], !id.isEmpty, ids.insert(id).inserted,
                  let href = item.attributes["href"], !href.isEmpty,
                  let mediaType = item.attributes["media-type"], !mediaType.isEmpty else {
                throw EPUBError.malformedXML(opfPath)
            }
            // EPUB 3 can declare remote resources. Do not retain or fetch them. A spine
            // reference to an omitted resource is treated like any other unusable itemref.
            guard let target = try? EPUBTarget.resolve(href, relativeTo: opfPath) else { continue }
            let resource = EPUBResource(path: target.path, mediaType: mediaType)
            itemsByID[id] = resource
            if manifest[target.path] == nil { manifest[target.path] = resource }
            let properties = item.attributes["properties"]?.split(whereSeparator: \.isWhitespace) ?? []
            if nav == nil, properties.contains("nav") { nav = resource }
            if ncx == nil, mediaType == "application/x-dtbncx+xml" { ncx = resource }
            if mediaType.hasPrefix("image/") {
                if coverImage == nil, properties.contains("cover-image") { coverImage = resource }
                if namedCover == nil, ["cover", "cover-image"].contains(id) { namedCover = resource }
            }
        }

        var positions: [EPUBSection] = []
        for item in spineNode.elements("itemref") {
            try checkEPUBCancellation(isCancelled)
            guard let id = item.attributes["idref"], let resource = itemsByID[id] else {
                throw EPUBError.invalidSpine
            }
            positions.append(EPUBSection(resource: resource, byteCount: try source.byteCount(for: resource.path)))
        }
        guard !positions.isEmpty else { throw EPUBError.invalidSpine }
        let spinePaths = Set(positions.map(\.resource.path))

        if let id = spineNode.attributes["toc"], let declaredNCX = itemsByID[id] { ncx = declaredNCX }
        var toc: [EPUBTOCEntry] = []
        if let nav, let doc = try optionalXML(nav) {
            toc = readNavigation(doc, path: nav.path, spinePaths: spinePaths)
        }
        if toc.isEmpty, let ncx, let doc = try optionalXML(ncx) {
            toc = readNCX(doc, path: ncx.path, spinePaths: spinePaths)
        }

        let metadata = opf.child("metadata")
        let coverID = metadata?.elements("meta").first { $0.attributes["name"] == "cover" }?.attributes["content"]
        let guideHref = opf.child("guide")?.elements("reference").first {
            $0.attributes["type"] == "cover"
        }?.attributes["href"]
        let guideCover = guideHref.flatMap { try? EPUBTarget.resolve($0, relativeTo: opfPath) }
            .flatMap { manifest[$0.path] }
        let cover = coverImage ?? coverID.flatMap { itemsByID[$0] } ?? guideCover ?? namedCover
        let title = metadata?.metadataText("title") ?? url.deletingPathExtension().lastPathComponent
        let author = metadata?.metadataText("creator")
        try checkEPUBCancellation(isCancelled)
        return EPUBPackage(source: source, title: title, author: author, spine: positions, toc: toc,
                           manifest: manifest, cover: cover)

        func optionalXML(_ resource: EPUBResource) throws -> EPUBXMLNode? {
            do { return try EPUBXML.parse(resource.path, from: source, isCancelled: isCancelled) }
            catch is CancellationError { throw CancellationError() }
            catch { return nil } // An unreadable TOC must not keep a readable spine from opening.
        }
    }

    private static func readNavigation(_ document: EPUBXMLNode, path: String,
                                       spinePaths: Set<String>) -> [EPUBTOCEntry] {
        guard let nav = document.firstDescendant(where: {
            $0.name == "nav" && $0.epubType?.split(whereSeparator: \.isWhitespace).contains("toc") == true
        }), let list = nav.child("ol") else { return [] }
        return entries(in: list)

        func entries(in list: EPUBXMLNode) -> [EPUBTOCEntry] {
            list.elements("li").compactMap { item in
                let label = item.children.first { $0.name == "a" || $0.name == "span" }
                let children = item.elements("ol").flatMap { entries(in: $0) }
                return tocEntry(label?.text, href: label?.attributes["href"], path: path,
                                spinePaths: spinePaths, children: children)
            }
        }
    }

    private static func readNCX(_ document: EPUBXMLNode, path: String,
                                spinePaths: Set<String>) -> [EPUBTOCEntry] {
        guard document.name == "ncx", let map = document.child("navMap") else { return [] }
        return entries(in: map)

        func entries(in parent: EPUBXMLNode) -> [EPUBTOCEntry] {
            parent.elements("navPoint").compactMap { point in
                tocEntry(point.child("navLabel")?.child("text")?.text,
                         href: point.child("content")?.attributes["src"], path: path,
                         spinePaths: spinePaths, children: entries(in: point))
            }
        }
    }

    private static func tocEntry(_ title: String?, href: String?, path: String, spinePaths: Set<String>,
                                 children: [EPUBTOCEntry]) -> EPUBTOCEntry? {
        let target = href.flatMap { try? EPUBTarget.resolve($0, relativeTo: path) }
            .flatMap { spinePaths.contains($0.path) ? $0 : nil }
        guard target != nil || !children.isEmpty else { return nil }
        return EPUBTOCEntry(title: title?.nonempty ?? target?.fragment ?? target?.path ?? "Untitled section",
                            target: target, children: children)
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

private final class EPUBXMLNode {
    enum Content {
        case text(String)
        case element(EPUBXMLNode)
    }

    let name: String
    let namespace: String?
    let attributes: [String: String]
    let epubType: String?
    var children: [EPUBXMLNode] = []
    var content: [Content] = []

    init(name: String, namespace: String?, attributes: [String: String], epubType: String?) {
        self.name = name
        self.namespace = namespace
        self.attributes = attributes
        self.epubType = epubType
    }

    var text: String {
        var text = ""
        appendText(to: &text)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func appendText(to result: inout String) {
        for part in content {
            switch part {
            case .text(let text): result += text
            case .element(let element): element.appendText(to: &result)
            }
        }
    }

    func elements(_ name: String) -> [EPUBXMLNode] { children.filter { $0.name == name && $0.namespace == namespace } }
    func child(_ name: String) -> EPUBXMLNode? { children.first { $0.name == name && $0.namespace == namespace } }

    func firstDescendant(where predicate: (EPUBXMLNode) -> Bool) -> EPUBXMLNode? {
        if predicate(self) { return self }
        for child in children {
            if let match = child.firstDescendant(where: predicate) { return match }
        }
        return nil
    }

    func metadataText(_ name: String) -> String? {
        children.lazy.filter { $0.name == name && $0.namespace == "http://purl.org/dc/elements/1.1/" }
            .compactMap { $0.text.nonempty }.first
    }
}

private final class EPUBXML: NSObject, XMLParserDelegate {
    // Bounds on metadata parsing, independent of the compressed size and of chapter reads.
    private static let byteLimit = 4 * 1024 * 1024
    private static let nodeLimit = 100_000
    private static let depthLimit = 64

    private let isCancelled: () -> Bool
    private var root: EPUBXMLNode?
    private var stack: [EPUBXMLNode] = []
    private var namespaces: [String: [String]] = [:]
    private var nodeCount = 0
    private var textBytes = 0
    private var stopped = false
    private var cancelled = false

    private init(isCancelled: @escaping () -> Bool) { self.isCancelled = isCancelled }

    static func parse(_ path: String, from source: any EPUBResourceSource,
                      isCancelled: @escaping () -> Bool) throws -> EPUBXMLNode {
        let data = try source.read(path, maxBytes: byteLimit, isCancelled: isCancelled)
        let parser = XMLParser(data: data)
        let builder = EPUBXML(isCancelled: isCancelled)
        parser.delegate = builder
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let success = parser.parse()
        if builder.cancelled { throw CancellationError() }
        try checkEPUBCancellation(isCancelled)
        guard success, parser.parserError == nil, !builder.stopped, builder.stack.isEmpty, let root = builder.root else {
            throw EPUBError.malformedXML(path)
        }
        return root
    }

    private func stop(_ parser: XMLParser) {
        stopped = true
        parser.abortParsing()
    }

    private func canContinue(_ parser: XMLParser) -> Bool {
        guard !stopped else { return false }
        if isCancelled() {
            cancelled = true
            stop(parser)
            return false
        }
        return true
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        namespaces[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        namespaces[prefix]?.removeLast()
        if namespaces[prefix]?.isEmpty == true { namespaces[prefix] = nil }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        guard canContinue(parser) else { return }
        guard nodeCount < Self.nodeLimit, stack.count < Self.depthLimit else {
            stop(parser)
            return
        }
        nodeCount += 1
        let epubType = attributeDict.first { key, _ in
            guard let colon = key.firstIndex(of: ":"), key[key.index(after: colon)...] == "type" else { return false }
            return namespaces[String(key[..<colon])]?.last == "http://www.idpf.org/2007/ops"
        }?.value
        let node = EPUBXMLNode(name: elementName, namespace: namespaceURI, attributes: attributeDict, epubType: epubType)
        if let parent = stack.last {
            parent.children.append(node)
            parent.content.append(.element(node))
        } else {
            guard root == nil else { stop(parser); return }
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard canContinue(parser) else { return }
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard canContinue(parser) else { return }
        textBytes += string.utf8.count
        guard textBytes <= Self.byteLimit else { stop(parser); return }
        stack.last?.content.append(.text(string))
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8) else { stop(parser); return }
        self.parser(parser, foundCharacters: text)
    }

    // Ignore external DTDs (common in EPUB 2). Reject entity declarations rather than
    // allowing user-defined substitutions in metadata or navigation.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { stop(parser) }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?) { stop(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        stop(parser)
        return nil
    }
}
