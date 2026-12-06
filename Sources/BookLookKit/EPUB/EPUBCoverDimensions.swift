import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An EPUB cover is only a metadata hint; never create a raster or follow SVG links.
enum EPUBCoverDimensions {
    private static let rasterLimit = 4 * 1024 * 1024
    private static let svgLimit = 128 * 1024
    private static let rasterTypes: [String: UTType] = [
        "image/jpeg": .jpeg, "image/png": .png, "image/gif": .gif,
        "image/webp": .webP, "image/avif": UTType(importedAs: "public.avif")
    ]

    static func supports(_ cover: EPUBResource) -> Bool {
        let type = cover.mediaType.lowercased()
        return type == "image/svg+xml" || rasterTypes[type] != nil
    }

    static func read(_ cover: EPUBResource, from source: any EPUBResourceSource,
                     isCancelled: () -> Bool) -> CGSize? {
        let type = cover.mediaType.lowercased()
        guard !isCancelled(), supports(cover) else { return nil }
        let svg = type == "image/svg+xml"
        guard let data = try? source.readIsolated(cover.path, maxBytes: svg ? svgLimit : rasterLimit,
                                                  isCancelled: isCancelled), !isCancelled() else { return nil }
        if svg { return SVGDimensions.parse(data, isCancelled: isCancelled) }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateWithData(data as CFData, options),
              let format = CGImageSourceGetType(image), let expected = rasterTypes[type],
              (format as String) == expected.identifier,
              CGImageSourceGetStatus(image) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0,
              !isCancelled() else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        guard (1...8).contains(orientation) else { return nil }
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}

private final class SVGDimensions: NSObject, XMLParserDelegate {
    private var depth = 0
    private var root: [String: String]?
    private var rejected = false

    private let isCancelled: () -> Bool

    private init(isCancelled: @escaping () -> Bool) { self.isCancelled = isCancelled }

    static func parse(_ data: Data, isCancelled: () -> Bool) -> CGSize? {
        withoutActuallyEscaping(isCancelled) { isCancelled in
            let delegate = SVGDimensions(isCancelled: isCancelled)
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(), parser.parserError == nil, !delegate.rejected, !isCancelled(),
                  let root = delegate.root else { return nil }
            return dimensions(root)
        }
    }

    private static func dimensions(_ root: [String: String]) -> CGSize? {
        // Missing and relative lengths can use a viewBox. Explicitly invalid
        // lengths must not get a preferred size (e.g. width="0").
        guard let width = length(root["width"]), let height = length(root["height"]) else { return nil }
        if case .absolute(let w) = width, case .absolute(let h) = height {
            return CGSize(width: w, height: h)
        }
        guard let viewBox = root["viewBox"], let parts = numberList(viewBox), parts.count == 4,
              parts[2] > 0, parts[3] > 0 else { return nil }
        return CGSize(width: parts[2], height: parts[3])
    }

    private static let number = #"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?"#
    private static let lengthPattern = try! NSRegularExpression(pattern: "^(\(number))(px|in|cm|mm|Q|q|pt|pc|%|em|ex|rem|ch|vw|vh|vmin|vmax)?$")
    private static let numberPattern = try! NSRegularExpression(pattern: "^\(number)$")

    private enum Length { case relative, absolute(Double) }

    private static func length(_ raw: String?) -> Length? {
        guard let raw else { return .relative }
        guard raw.utf8.count <= 128 else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        if text == "auto" { return .relative }
        guard let match = lengthPattern.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)),
              let value = Double(text.substring(with: match.range(at: 1))), value.isFinite, value > 0 else { return nil }
        let unit = match.range(at: 2)
        let scale: Double
        switch unit.location == NSNotFound ? "px" : text.substring(with: unit) {
        case "in": scale = 96
        case "cm": scale = 96 / 2.54
        case "mm": scale = 96 / 25.4
        case "q", "Q": scale = 96 / 101.6
        case "pt": scale = 96 / 72
        case "pc": scale = 16
        case "px": scale = 1
        default: return .relative
        }
        let pixels = value * scale
        return pixels.isFinite ? .absolute(pixels) : nil
    }

    private static func numberList(_ raw: String) -> [Double]? {
        guard raw.utf8.count <= 512 else { return nil }
        var values: [Double] = []
        for group in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = group.split(whereSeparator: \.isWhitespace)
            guard !parts.isEmpty else { return nil }
            for part in parts {
                let text = String(part)
                guard values.count < 4,
                      numberPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil,
                      let value = Double(text), value.isFinite else { return nil }
                values.append(value)
            }
        }
        return values
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard !isCancelled() else { reject(parser); return }
        depth += 1
        if depth == 1 {
            // CSS can override width and height. Do not resolve styles just for a hint.
            guard elementName == "svg", namespaceURI == "http://www.w3.org/2000/svg",
                  attributes["style", default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                reject(parser)
                return
            }
            root = attributes
        } else if depth > 64 || elementName == "style" {
            reject(parser)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard !isCancelled() else { reject(parser); return }
        depth -= 1
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        if target == "xml-stylesheet" { reject(parser) }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        reject(parser)
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                publicID: String?, systemID: String?) {
        reject(parser)
    }

    private func reject(_ parser: XMLParser) {
        rejected = true
        parser.abortParsing()
    }
}
