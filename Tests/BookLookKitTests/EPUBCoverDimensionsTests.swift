import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import ZIPFoundation
@testable import BookLookKit

final class EPUBCoverDimensionsTests: XCTestCase {
    func testDeclaredCoversInZipWithoutChangingSpine() throws {
        let raster = try orientedJPEG()
        for (version, type, bytes, expected) in [
            (2, "image/jpeg", raster, CGSize(width: 5, height: 3)),
            (3, "image/svg+xml", svg("viewBox='-2 0, 200 300' width='100%'"), CGSize(width: 200, height: 300))
        ] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let file = root.appendingPathComponent("fixture.epub")
            do {
                let archive = try Archive(url: file, accessMode: .create)
                for (path, data) in EPUBCoverFixture.entries(version: version, type: type, bytes: bytes) {
                    try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { offset, count in
                        data.subdata(in: Int(offset)..<(Int(offset) + count))
                    }
                }
            }
            let book = try EPUBPackage.open(file)
            XCTAssertEqual(book.spine.map(\.resource.path), ["OPS/start.xhtml"])
            let cover = try XCTUnwrap(book.cover)
            XCTAssertEqual(EPUBCoverDimensions.read(cover, from: book.source, isCancelled: { false }), expected)
            XCTAssertEqual(book.spine.map(\.resource.path), ["OPS/start.xhtml"])
        }
    }

    func testIsolatedCoverReadRejectsArchiveReplacementAndDistantFooter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.epub")
        func write(_ url: URL, art: Data) throws {
            let archive = try Archive(url: url, accessMode: .create)
            for (path, data) in EPUBCoverFixture.entries(type: "image/svg+xml", bytes: art) {
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { offset, count in
                    data.subdata(in: Int(offset)..<(Int(offset) + count))
                }
            }
        }
        try write(file, art: svg("viewBox='0 0 200 300'"))
        let book = try EPUBPackage.open(file)
        let cover = try XCTUnwrap(book.cover)
        let replacement = root.appendingPathComponent("replacement.epub")
        try write(replacement, art: svg("viewBox='0 0 300 200'"))
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("original.epub"))
        try FileManager.default.moveItem(at: replacement, to: file)
        XCTAssertNil(EPUBCoverDimensions.read(cover, from: book.source, isCancelled: { false }))
        XCTAssertFalse(try book.source.read("OPS/start.xhtml", maxBytes: 1024, isCancelled: { false }).isEmpty)

        let padded = root.appendingPathComponent("padded.epub")
        try write(padded, art: svg("viewBox='0 0 200 300'"))
        do {
            let output = try FileHandle(forWritingTo: padded)
            defer { try? output.close() }
            _ = try output.seekToEnd()
            try output.write(contentsOf: Data(repeating: 0, count: 70_000))
        }
        let paddedBook = try EPUBPackage.open(padded)
        let paddedCover = try XCTUnwrap(paddedBook.cover)
        XCTAssertNil(EPUBCoverDimensions.read(paddedCover, from: paddedBook.source, isCancelled: { false }))
        XCTAssertFalse(try paddedBook.source.read("OPS/start.xhtml", maxBytes: 1024, isCancelled: { false }).isEmpty)
    }

    func testSVGIntrinsicDimensionsWithoutResolvingLinks() {
        let source = CoverOnlySource(bytes: svg("width='2in' height='72pt' viewBox='0 0 1 1'", content: "<image href='https://example.invalid/a.png'/><image href='../ghost.png'/>"))
        XCTAssertEqual(read("image/svg+xml", source), CGSize(width: 192, height: 96))
    }

    func testUnsupportedMalformedOversizedMissingAndCancelledAssets() throws {
        XCTAssertNil(read("application/xhtml+xml", CoverOnlySource(bytes: nil, mustNotRead: true)))
        XCTAssertNil(read("image/tiff", CoverOnlySource(bytes: nil, mustNotRead: true)))
        XCTAssertNil(read("image/png", CoverOnlySource(bytes: nil)))
        XCTAssertNil(read("image/png", CoverOnlySource(bytes: Data(count: 4 * 1024 * 1024 + 1))))
        XCTAssertNil(read("image/svg+xml", CoverOnlySource(bytes: Data(count: 128 * 1024 + 1))))
        XCTAssertNil(read("image/png", CoverOnlySource(bytes: try orientedJPEG()))) // declared type does not match bytes
        XCTAssertNil(read("image/png", CoverOnlySource(bytes: Data("broken".utf8))))
        XCTAssertNil(read("image/png", CoverOnlySource(bytes: nil, mustNotRead: true), cancelled: true))
        for data in [svg("viewBox='0, 0,, 1, 2'"), svg("viewBox='0 0 1e999 5'"), svg("width='0' height='10'"),
                     svg("width='0' height='10' viewBox='0 0 200 300'"),
                     svg("width='nonsense' viewBox='0 0 200 300'"),
                     svg("width='10' height='20' style='width:20px;height:10px'"),
                     svg("width='10' height='20'", content: "<style>svg { width:20px; height:10px; }</style>"),
                     svg("width='10' height='20'", content: "<broken>"),
                     Data(#"<!DOCTYPE svg [<!ENTITY w '120'>]><svg xmlns="http://www.w3.org/2000/svg" width="&w;" height="100"/>"#.utf8)] {
            XCTAssertNil(read("image/svg+xml", CoverOnlySource(bytes: data)))
        }
    }

    func testExternalManifestCoverIsNotSelected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try EPUBCoverFixture.writeDirectory(root, type: "image/png", bytes: nil, href: "https://example.invalid/cover.png")
        let book = try EPUBPackage.open(root)
        XCTAssertNil(book.cover)
        XCTAssertEqual(book.spine.first?.resource.path, "OPS/start.xhtml")
    }

    private func read(_ mime: String, _ source: CoverOnlySource, cancelled: Bool = false) -> CGSize? {
        EPUBCoverDimensions.read(EPUBResource(path: "cover", mediaType: mime), from: source, isCancelled: { cancelled })
    }

    private func svg(_ attributes: String, content: String = "") -> Data {
        Data("<svg xmlns='http://www.w3.org/2000/svg' \(attributes)>\(content)</svg>".utf8)
    }

    private func orientedJPEG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 5, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

private struct CoverOnlySource: EPUBResourceSource {
    let bytes: Data?
    var mustNotRead = false

    func byteCount(for path: String) throws -> UInt64 { UInt64(bytes?.count ?? 0) }

    func stream(_ path: String, maxBytes: Int, isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        XCTAssertFalse(mustNotRead)
        XCTAssertEqual(path, "cover")
        let limit = bytes?.starts(with: Data("<".utf8)) == true ? 128 * 1024 : 4 * 1024 * 1024
        XCTAssertLessThanOrEqual(maxBytes, limit)
        guard let bytes else { throw EPUBError.missingResource(path) }
        guard bytes.count <= maxBytes else { throw EPUBError.oversizedResource(path) }
        try consume(bytes)
    }
}

enum EPUBCoverFixture {
    static func entries(version: Int = 3, type: String, bytes: Data?, href: String = "art") -> [String: Data] {
        var files = [
            "META-INF/container.xml": #"<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"#,
            "OPS/book.opf": """
                <package version="\(version).0"><metadata>\(version == 2 ? #"<meta name="cover" content="art"/>"# : "")</metadata><manifest>
                <item id="start" href="start.xhtml" media-type="application/xhtml+xml"/>
                <item id="art" href="\(href)" media-type="\(type)" \(version == 3 ? #"properties="cover-image""# : "")/>
                </manifest><spine><itemref idref="start"/></spine></package>
                """,
            "OPS/start.xhtml": #"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Opening text, not cover art</p></body></html>"#
        ].mapValues { Data($0.utf8) }
        files["OPS/art"] = bytes
        return files
    }

    static func writeDirectory(_ root: URL, type: String, bytes: Data?, href: String = "art") throws {
        for (path, data) in entries(type: type, bytes: bytes, href: href) {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
    }
}
