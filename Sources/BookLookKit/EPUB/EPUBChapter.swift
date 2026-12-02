import Foundation

/// Prepares untrusted markup for a script-disabled chapter frame. The frame and
/// the browser's resource and navigation policy also enforce isolation.
enum EPUBChapter {
    static let policy = "default-src 'none'; script-src 'none'; style-src 'unsafe-inline' epub-res:; img-src epub-res: data:; font-src epub-res: data:; base-uri 'none'; form-action 'none'"

    static func html(_ data: Data) throws -> Data {
        let document = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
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
