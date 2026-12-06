import Foundation

/// Prepares untrusted markup for a script-disabled chapter frame. The frame and
/// the browser's resource and navigation policy also enforce isolation.
enum EPUBChapter {
    static let policy = "default-src 'none'; script-src 'none'; style-src 'unsafe-inline' epub-res:; img-src epub-res: data:; font-src epub-res: data:; base-uri 'none'; form-action 'none'"

    static func html(_ data: Data, isXHTML: Bool = true) throws -> Data {
        // XHTML defaults to UTF-8, but HTML tidy can guess a legacy encoding
        // and silently drop punctuation. Mark valid UTF-8 before it tidies.
        // Leave explicit XML declarations, existing BOMs, UTF-16, and ordinary
        // HTML to the parser. A legacy byte sequence can also be valid UTF-8.
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
        let hasXMLDeclaration = data.starts(with: "<?xml".utf8)
            && data.dropFirst(5).first.map { [0x09, 0x0A, 0x0D, 0x20].contains($0) } == true
        let input: Data
        if isXHTML, !hasXMLDeclaration, !data.starts(with: utf8BOM), !data.contains(0),
           String(data: data, encoding: .utf8) != nil {
            var marked = Data(capacity: data.count + utf8BOM.count)
            marked.append(contentsOf: utf8BOM)
            marked.append(data)
            input = marked
        } else {
            input = data
        }
        let document = try XMLDocument(data: input, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement(), root.localName?.lowercased() == "html" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let removed = Set(["script", "iframe", "frame", "frameset", "object", "embed", "applet", "base", "portal", "form", "foreignobject", "noscript"])
        let removedAttributes = Set(["srcdoc", "ping", "target", "formaction", "download", "xml:base"])
        var pending = [root]
        while let node = pending.popLast() {
            let name = node.localName?.lowercased() ?? ""
            if removed.contains(name)
                || (name == "meta" && node.attribute(forName: "http-equiv") != nil)
                || (name == "link" && node.attribute(forName: "rel")?.stringValue?.lowercased() != "stylesheet") {
                node.detach()
                continue
            }
            for attribute in node.attributes ?? [] {
                guard let name = attribute.name else { continue }
                let key = name.lowercased()
                if key.hasPrefix("on") || removedAttributes.contains(key) {
                    node.removeAttribute(forName: name)
                }
            }
            pending.append(contentsOf: node.children?.compactMap { $0 as? XMLElement } ?? [])
        }
        guard let head = root.children?.compactMap({ $0 as? XMLElement }).first(where: { $0.localName == "head" }),
              root.children?.compactMap({ $0 as? XMLElement }).contains(where: { $0.localName == "body" }) == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let meta = XMLElement(name: "meta")
        meta.setAttributesWith(["http-equiv": "Content-Security-Policy", "content": policy])
        head.insertChild(meta, at: 0)
        // Serialize the root only; the original DTD and processing instructions
        // are not part of the document delivered to WebKit.
        // WebKit parses this as HTML. A self-closing <title/> would swallow the
        // body as raw text, and <a/> would accidentally wrap later paragraphs.
        return Data(("<!doctype html>\n" + root.xmlString(options: .nodeExpandEmptyElement)).utf8)
    }
}
