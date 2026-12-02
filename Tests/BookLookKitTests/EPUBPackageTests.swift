import XCTest
import ZIPFoundation
@testable import BookLookKit

final class EPUBPackageTests: XCTestCase {
    func testEPUB2NCXAndEPUB3NavInBothFormats() throws {
        try withWorkspace { workspace in
            for version in [2, 3] {
                let files = fixture(version: version)
                for unpacked in [true, false] {
                    let url = try makePackage(files, in: workspace, unpacked: unpacked)
                    let book = try EPUBPackage.open(url)
                    XCTAssertEqual(book.title, "A & B")
                    XCTAssertEqual(book.author, "Author Name")
                    XCTAssertEqual(book.spine.map(\.resource.path), ["OPS/Text/First.xhtml", "OPS/Text/Last page.xhtml"])
                    XCTAssertEqual(book.spine.map(\.byteCount), [5, 4])
                    XCTAssertEqual(book.manifest["OPS/Styles/main.css"]?.mediaType, "text/css")
                    XCTAssertEqual(book.cover?.path, version == 3 ? "OPS/front.svg" : "OPS/legacy.png")
                    XCTAssertNil(book.manifest["https://example.invalid/book.css"])
                    let first = EPUBTarget(path: "OPS/Text/First.xhtml", fragment: "intro")
                    let last = EPUBTarget(path: "OPS/Text/Last page.xhtml", fragment: "café")
                    XCTAssertEqual(book.toc, [EPUBTOCEntry(title: "Part One", target: version == 2 ? first : nil,
                        children: [EPUBTOCEntry(title: "Last page", target: last, children: [])])])
                    XCTAssertEqual(try book.source.read(last.path, maxBytes: 4, isCancelled: { false }), Data("last".utf8))
                    XCTAssertThrowsError(try book.source.read(last.path, maxBytes: 3, isCancelled: { false })) {
                        XCTAssertEqual($0 as? EPUBError, .oversizedResource(last.path))
                    }
                }
            }
        }
    }

    func testMissingOrMalformedTOCLeavesSpineReadable() throws {
        try withWorkspace { workspace in
            for version in [2, 3] {
                let navPath = version == 2 ? "OPS/Nav/book.ncx" : "OPS/Nav/book.xhtml"
                for navContents in [nil, "<incomplete>"] {
                    var files = fixture(version: version)
                    files[navPath] = navContents
                    let url = try makePackage(files, in: workspace, unpacked: version == 3)
                    let book = try EPUBPackage.open(url)
                    XCTAssertTrue(book.toc.isEmpty)
                    XCTAssertEqual(book.spine.count, 2)
                }
            }
        }
    }

    func testCoverFallbacks() throws {
        try withWorkspace { workspace in
            var files = fixture(version: 3)
            let path = "OPS/book.opf"
            files[path] = try XCTUnwrap(files[path]).replacingOccurrences(of: "properties=\"cover-image\"", with: "")
                .replacingOccurrences(of: "<meta name=\"cover\" content=\"legacy\"/>", with: "")
                .replacingOccurrences(of: "</package>", with: """
                    <guide><reference type="cover" href="front.svg"/></guide></package>
                    """)
            let guide = try EPUBPackage.open(makePackage(files, in: workspace, unpacked: true))
            XCTAssertEqual(guide.cover?.path, "OPS/front.svg")
            files[path] = try XCTUnwrap(files[path]).replacingOccurrences(of: "type=\"cover\"", with: "type=\"other\"")
                .replacingOccurrences(of: "id=\"front\"", with: "id=\"cover\"")
            let named = try EPUBPackage.open(makePackage(files, in: workspace, unpacked: false))
            XCTAssertEqual(named.cover?.path, "OPS/front.svg")
        }
    }

    func testPackageErrorsAndRecovery() throws {
        try withWorkspace { workspace in
            let invalidZIP = workspace.appendingPathComponent("Invalid.epub")
            try Data("not a ZIP".utf8).write(to: invalidZIP)
            XCTAssertThrowsError(try EPUBPackage.open(invalidZIP))

            let valid = fixture(version: 3)
            let opf = try XCTUnwrap(valid["OPS/book.opf"])
            let mutations: [(String, String?)] = [
                ("META-INF/container.xml", nil),
                ("META-INF/container.xml", "<container>"),
                ("META-INF/container.xml", "<container/>"),
                ("OPS/book.opf", nil),
                ("OPS/book.opf", opf.replacingOccurrences(of: "idref=\"first\"", with: "idref=\"unknown\"")),
                ("OPS/book.opf", opf.replacingOccurrences(of: "<itemref idref=\"first\"/><itemref idref=\"last\"/>", with: "")),
                ("OPS/Text/Last page.xhtml", nil)
            ]
            for (path, contents) in mutations {
                var files = valid
                files[path] = contents
                let url = try makePackage(files, in: workspace, unpacked: true)
                XCTAssertThrowsError(try EPUBPackage.open(url), "Expected error for changed \(path)")
            }
            let good = try makePackage(valid, in: workspace, unpacked: false)
            XCTAssertThrowsError(try EPUBPackage.open(good, isCancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(try EPUBPackage.open(good).spine.count, 2)
        }
    }

    func testXMLUsesNoCustomEntitiesAndRejectsExcessiveDepth() throws {
        try withWorkspace { workspace in
            for prefix in ["<!DOCTYPE package [<!ENTITY label 'Benign fixture label'>]>",
                           "<!DOCTYPE package SYSTEM 'entity-fixture.dtd'>"] {
                var files = fixture(version: 3)
                files["OPS/entity-fixture.dtd"] = "<!ENTITY label 'Benign fixture label'>"
                let opf = try XCTUnwrap(files["OPS/book.opf"])
                let replaced = opf.replacingOccurrences(of: "A &amp; B", with: "&label;")
                files["OPS/book.opf"] = prefix + replaced
                XCTAssertThrowsError(try EPUBPackage.open(makePackage(files, in: workspace, unpacked: true)))
            }
            var files = fixture(version: 3)
            let opf = try XCTUnwrap(files["OPS/book.opf"])
            let nested = String(repeating: "<extra>", count: 80) + String(repeating: "</extra>", count: 80)
            files["OPS/book.opf"] = opf.replacingOccurrences(of: "</package>", with: nested + "</package>")
            XCTAssertThrowsError(try EPUBPackage.open(makePackage(files, in: workspace, unpacked: false)))
        }
    }

    func testLocalURLResolutionAndBoundaries() throws {
        let base = "OPS/Nav/toc.xhtml"
        XCTAssertEqual(try EPUBTarget.resolve("../Text/a%20b%23c.xhtml?query#caf%C3%A9", relativeTo: base),
                       EPUBTarget(path: "OPS/Text/a b#c.xhtml", fragment: "café"))
        XCTAssertEqual(try EPUBTarget.resolve("#anchor", relativeTo: base), EPUBTarget(path: base, fragment: "anchor"))
        XCTAssertEqual(try EPUBTarget.resolve("./%252e%252e.xhtml", relativeTo: base).path, "OPS/Nav/%2e%2e.xhtml")
        for href in ["https://example.invalid/a", "file:///tmp/a", "//example.invalid/a", "/tmp/a", "../../../a",
                     "%2e%2e/%2e%2e/%2e%2e/a", "%2fa", "x%5cy", "x%00y", "%GG", "%2F%CC%81"] {
            XCTAssertThrowsError(try EPUBTarget.resolve(href, relativeTo: base), href)
        }
    }

    func testDirectoryAndArchiveRejectSymlinksAndUnnormalizedPaths() throws {
        try withWorkspace { workspace in
            let outside = workspace.appendingPathComponent("Outside", isDirectory: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            let sibling = outside.appendingPathComponent("note.txt")
            try Data("outside".utf8).write(to: sibling)
            let folder = try makePackage(["inside.txt": "inside"], in: workspace, unpacked: true)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: sibling)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
            let zip = workspace.appendingPathComponent("Paths.epub")
            do {
                let archive = try Archive(url: zip, accessMode: .create)
                try add("inside", at: "inside.txt", to: archive)
                try add("../Outside/note.txt", at: "link.txt", to: archive, type: .symlink)
                try add("../Outside", at: "link/", to: archive, type: .symlink)
                try add("ambiguous", at: "link/note.txt", to: archive)
                try add("noncanonical", at: "../Outside/note.txt", to: archive)
            }
            let alias = workspace.appendingPathComponent("Alias.epub", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            XCTAssertThrowsError(try openEPUBSource(alias, isCancelled: { false }))
            for url in [folder, zip] {
                let source = try openEPUBSource(url, isCancelled: { false })
                XCTAssertEqual(try source.byteCount(for: "inside.txt"), 6)
                for path in ["link.txt", "link/note.txt", "../Outside/note.txt", "./inside.txt", "/inside.txt"] {
                    XCTAssertThrowsError(try source.byteCount(for: path), path)
                    XCTAssertThrowsError(try source.read(path, maxBytes: 64, isCancelled: { false }), path)
                }
            }
        }
    }

    func testDecompressionCancelsInFlightAndArchiveRemainsUsable() throws {
        try withWorkspace { workspace in
            let zip = workspace.appendingPathComponent("Compressed.epub")
            let bytes = 512 * 1024
            do {
                let archive = try Archive(url: zip, accessMode: .create)
                try add(String(repeating: "a", count: bytes), at: "chapter.xhtml", to: archive, method: .deflate)
            }
            let source = try openEPUBSource(zip, isCancelled: { false })
            var checks = 0
            XCTAssertThrowsError(try source.read("chapter.xhtml", maxBytes: bytes, isCancelled: {
                checks += 1
                return checks >= 5 // Past preflight and into the decompression consumer.
            })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(checks, 5)
            XCTAssertEqual(try source.read("chapter.xhtml", maxBytes: bytes, isCancelled: { false }).count, bytes)
        }
    }

    func testUnrelatedArchivedPayloadIsNotReadWhileOpeningBook() throws {
        try withWorkspace { workspace in
            var files = fixture(version: 3)
            let payload = "unreferenced cover bytes"
            files["OPS/front.svg"] = payload
            let zip = try makePackage(files, in: workspace, unpacked: false)
            var archive = try Data(contentsOf: zip)
            let range = try XCTUnwrap(archive.range(of: Data(payload.utf8)))
            archive[range.lowerBound] ^= 1 // Bad CRC for this payload only.
            try archive.write(to: zip)
            let book = try EPUBPackage.open(zip)
            let cover = try XCTUnwrap(book.cover)
            XCTAssertThrowsError(try book.source.read(cover.path, maxBytes: 64, isCancelled: { false })) {
                XCTAssertEqual($0 as? EPUBError, .unreadableResource(cover.path))
            }
            XCTAssertEqual(try book.source.read(book.spine[0].resource.path, maxBytes: 5, isCancelled: { false }), Data("first".utf8))
        }
    }

    private func withWorkspace(_ run: (URL) throws -> Void) throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try run(workspace)
    }

    private func makePackage(_ files: [String: String], in workspace: URL, unpacked: Bool) throws -> URL {
        let url = workspace.appendingPathComponent("\(UUID()).epub", isDirectory: unpacked)
        if unpacked {
            for (path, text) in files {
                let target = url.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: target)
            }
        } else {
            let archive = try Archive(url: url, accessMode: .create)
            for (path, text) in files.sorted(by: { $0.key > $1.key }) { try add(text, at: path, to: archive) }
        }
        return url
    }

    private func add(_ contents: String, at path: String, to archive: Archive, type: Entry.EntryType = .file,
                     method: CompressionMethod = .none) throws {
        let data = Data(contents.utf8)
        try archive.addEntry(with: path, type: type, uncompressedSize: Int64(data.count), compressionMethod: method) { offset, size in
            data.subdata(in: Int(offset)..<(Int(offset) + size))
        }
    }

    private func fixture(version: Int) -> [String: String] {
        let navItem = version == 3
            ? #"<item id="nav" href="Nav/book.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#
            : #"<item id="ncx" href="Nav/book.ncx" media-type="application/x-dtbncx+xml"/>"#
        var files = [
            "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
            "OPS/book.opf": """
                <package version="\(version).0" xmlns="http://www.idpf.org/2007/opf" xmlns:d="http://purl.org/dc/elements/1.1/">
                  <metadata><d:title>A &amp; B</d:title><d:creator>Author Name</d:creator><meta name="cover" content="legacy"/></metadata>
                  <manifest>
                    \(navItem)
                    <item id="last" href="Text/Last%20page.xhtml" media-type="application/xhtml+xml"/>
                    <item id="first" href="Text/First.xhtml" media-type="application/xhtml+xml"/>
                    <item id="style" href="Styles/main.css" media-type="text/css"/>
                    <item id="front" href="front.svg" media-type="image/svg+xml" \(version == 3 ? #"properties="cover-image""# : "")/>
                    <item id="legacy" href="legacy.png" media-type="image/png"/>
                    <item id="external" href="https://example.invalid/book.css" media-type="text/css"/>
                  </manifest>
                  <spine \(version == 2 ? #"toc="ncx""# : "")><itemref idref="first"/><itemref idref="last"/></spine>
                </package>
                """,
            "OPS/Text/First.xhtml": "first",
            "OPS/Text/Last page.xhtml": "last",
            "OPS/Styles/main.css": "body {}",
            "OPS/front.svg": "<svg/>",
            "OPS/legacy.png": "unused cover fixture"
        ]
        if version == 3 {
            files["OPS/Nav/book.xhtml"] = """
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:reading="http://www.idpf.org/2007/ops"><body>
                  <nav reading:type="landmarks"><ol><li><a href="../Text/First.xhtml">Ignored</a></li></ol></nav>
                  <nav reading:type="toc"><ol><li><span>Part <b>One</b></span><ol>
                    <li><a href="../Text/Last%20page.xhtml#caf%C3%A9">Last page</a></li>
                    <li><a href="https://example.invalid/">External</a></li>
                    <li><a href="../not-in-spine.xhtml">Missing</a></li>
                  </ol></li></ol></nav>
                </body></html>
                """
        } else {
            files["OPS/Nav/book.ncx"] = """
                <!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
                  <navPoint><navLabel><text>Part One</text></navLabel><content src="../Text/First.xhtml#intro"/>
                    <navPoint><navLabel><text>Last page</text></navLabel><content src="../Text/Last%20page.xhtml#caf%C3%A9"/></navPoint>
                  </navPoint>
                </navMap></ncx>
                """
        }
        return files
    }
}
