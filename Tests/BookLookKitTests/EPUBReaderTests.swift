import AppKit
import Network
import WebKit
import XCTest
@testable import BookLookKit

final class EPUBReaderTests: XCTestCase {
    func testSanitizerExpandsEmptyXHTMLTitleAndAnchorForHTMLParsing() throws {
        let source = """
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title/></head>
              <body><a id="start"/><p>Text after the anchor</p></body>
            </html>
            """
        let html = String(decoding: try EPUBChapter.html(Data(source.utf8)), as: UTF8.self)
        XCTAssertTrue(html.contains("<title></title>"), html)
        XCTAssertNotNil(html.range(of: #"<a\b[^>]*\bid="start"[^>]*></a>\s*<p>Text after the anchor\s*</p>"#,
                                  options: .regularExpression), html)
    }

    func testSanitizerRemovesBookScriptAndEventHandlerButKeepsLocalMarkup() throws {
        let source = """
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>Fixture</title><script>console.log('publisher script')</script>
                <link rel="stylesheet" href="../Styles/main.css"/></head>
              <body><p onclick="console.log('publisher event')">Readable text</p>
                <img src="../Images/mark.svg" alt="Mark"/><a href="#start">Start</a></body>
            </html>
            """
        let html = try EPUBChapter.html(Data(source.utf8))
        // Drop the HTML doctype before inspecting the serialized root as XML.
        let root = try XCTUnwrap(html.firstIndex(of: 0x0A))
        let document = try XMLDocument(data: Data(html.suffix(from: html.index(after: root))),
                                       options: [.nodeLoadExternalEntitiesNever])
        XCTAssertTrue(try document.nodes(forXPath: "//*[local-name()='script'] | //@onclick").isEmpty)
        let firstHeadChild = try XCTUnwrap(document.nodes(forXPath: "//*[local-name()='head']/*[1]").first as? XMLElement)
        XCTAssertEqual(firstHeadChild.attribute(forName: "http-equiv")?.stringValue, "Content-Security-Policy")
        let policy = try XCTUnwrap(firstHeadChild.attribute(forName: "content")?.stringValue)
        XCTAssertTrue(policy.contains("script-src 'none'"))
        XCTAssertTrue(policy.contains("img-src epub-res: data:;"))
        XCTAssertEqual(try document.nodes(forXPath: "//*[local-name()='link']/@href").first?.stringValue, "../Styles/main.css")
        XCTAssertEqual(try document.nodes(forXPath: "//*[local-name()='img']/@src").first?.stringValue, "../Images/mark.svg")
        XCTAssertEqual(try document.nodes(forXPath: "//*[local-name()='a']/@href").first?.stringValue, "#start")
    }

    func testSanitizerPreservesUnicodeInUTF8XHTMLWithoutAnEncodingDeclaration() throws {
        let text = "“Hello,” she said. It’s a café — 日本語."
        for meta in ["", #"<meta charset="utf-8"/>"#] {
            let chapter = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Fixture</title>\#(meta)</head><body><p>\#(text) &lsquo;quote&rsquo;</p></body></html>"#
            let html = String(decoding: try EPUBChapter.html(Data(chapter.utf8)), as: UTF8.self)
            XCTAssertTrue(html.contains("\(text) ‘quote’"), html)
        }
    }

    func testSanitizerPreservesExplicitLegacyEncodingEvenForBytesValidAsUTF8() throws {
        let chapter = #"<?xml version="1.0" encoding="ISO-8859-1"?><html><head><title>Fixture</title></head><body><p>Ã©</p></body></html>"#
        let data = try XCTUnwrap(chapter.data(using: .isoLatin1))
        XCTAssertNotNil(String(data: data, encoding: .utf8))
        let html = String(decoding: try EPUBChapter.html(data), as: UTF8.self)
        XCTAssertTrue(html.contains("<p>Ã©</p>"), html)
    }

    @MainActor
    func testReaderDisplaysAndSelectsQuotesInUTF8ChapterWithoutAnEncodingDeclaration() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Unicode dialogue", sections: 1)
            let text = "“Hello,” she said. It’s a café — 日本語."
            let chapter = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Fixture</title></head><body><p id="dialogue">\#(text)</p></body></html>"#
            try Data(chapter.utf8).write(to: book.appendingPathComponent("OPS/Text/0.xhtml"))
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let selected = try await browser.evaluateJavaScript("""
                (() => {
                  const chapter = document.querySelector('iframe').contentWindow;
                  const range = chapter.document.createRange();
                  range.selectNodeContents(chapter.document.getElementById('dialogue'));
                  const selection = chapter.getSelection();
                  selection.removeAllRanges();
                  selection.addRange(range);
                  return selection.toString().trim();
                })()
                """) as? String
            XCTAssertEqual(selected, text)
        }
    }

    @MainActor
    func testDirectoryBookSnapshotsReachLastSectionWithoutKeepingFirstMounted() async throws {
        try await withReader { reader, workspace in
            let sectionCount = 250
            let book = try makeBook(in: workspace, title: "Long Book", sections: sectionCount)
            reader.open(book)
            let pageCount = try await reader.snapshotPageCount()
            XCTAssertGreaterThan(pageCount, 2)

            let firstImage = try await reader.snapshot(page: 1)
            XCTAssertGreaterThan(firstImage.size.width, 0)
            XCTAssertGreaterThan(firstImage.size.height, 0)
            let webView = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            XCTAssertEqual(webView.url?.scheme, "epub-res")
            let first = try await bounds(in: webView)
            XCTAssertEqual(first.scrollY, 0, accuracy: 1)
            XCTAssertEqual(first.anchor.index, 0)
            XCTAssertTrue(first.mounted.contains(0))
            XCTAssertFalse(first.mounted.contains(sectionCount - 1))
            XCTAssertLessThanOrEqual(first.mounted.count, 16)
            let firstHeading = try await heading(in: webView, section: 0)
            XCTAssertEqual(firstHeading, "Long Book section 0")

            let lastImage = try await reader.snapshot(page: pageCount)
            XCTAssertEqual(lastImage.size, firstImage.size)
            let last = try await bounds(in: webView)
            XCTAssertGreaterThan(last.total, last.height)
            XCTAssertEqual(last.scrollY, last.total - last.height, accuracy: 2)
            XCTAssertTrue(last.mounted.contains(sectionCount - 1))
            XCTAssertFalse(last.mounted.contains(0))
            XCTAssertLessThanOrEqual(last.mounted.count, 16)
            let lastHeading = try await heading(in: webView, section: sectionCount - 1)
            XCTAssertEqual(lastHeading, "Long Book section 249")
        }
    }

    @MainActor
    func testInvalidBookShowsErrorAndOnlyReplacementSessionSurvives() async throws {
        try await withReader { reader, workspace in
            let invalid = workspace.appendingPathComponent("Invalid.epub")
            try Data("not an EPUB archive".utf8).write(to: invalid)
            let obsolete = try makeBook(in: workspace, title: "Obsolete", sections: 250)
            let replacement = try makeBook(in: workspace, title: "Replacement", sections: 3)

            reader.open(invalid)
            do {
                _ = try await reader.snapshotPageCount()
                XCTFail("Invalid input should not report snapshot pages")
            } catch {
                XCTAssertTrue(error.localizedDescription.hasPrefix("Cannot open this EPUB:"), "\(error)")
            }
            let errorLabel: NSTextField? = descendant(of: reader.view) { view in
                guard let field = view as? NSTextField, !field.isHidden,
                      field.stringValue.hasPrefix("Cannot open this EPUB:") else { return nil }
                return field
            }
            XCTAssertNotNil(errorLabel)
            XCTAssertNil(descendant(of: reader.view, matching: { $0 as? WKWebView }))

            // Same actor turn: neither superseded open can deliver its result to the UI before replacement.
            reader.open(obsolete)
            reader.open(invalid)
            reader.open(replacement)
            _ = try await reader.snapshot(page: 1)
            let webView = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let title = try await heading(in: webView, section: 0)
            XCTAssertEqual(title, "Replacement section 0")
            XCTAssertTrue(errorLabel?.isHidden == true)

            reader.stop()
            XCTAssertNil(webView.superview)
            XCTAssertNil(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            do {
                _ = try await reader.snapshotPageCount()
                XCTFail("A stopped preview should not retain the replacement's page map")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("closed"), "\(error)")
            }
        }
    }

    @MainActor
    func testChapterRendersLocalAssetsButBlocksScriptAndRemoteImage() async throws {
        try await withReader { reader, workspace in
            let server = try LoopbackImageServer()
            defer { server.listener.cancel() }
            let ready = expectation(description: "loopback image server ready")
            server.listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
            server.listener.start(queue: server.queue)
            await fulfillment(of: [ready], timeout: 5)
            let port = try XCTUnwrap(server.listener.port)
            let imageURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port.rawValue)/image.svg"))

            // Positive control: this URL serves an image rather than merely failing DNS or connection.
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let request = URLRequest(url: imageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(data, LoopbackImageServer.image)
            XCTAssertEqual(server.connectionCount, 1)

            let book = try makeBook(in: workspace, title: "Offline Book", sections: 3, remoteImage: imageURL)
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let webView = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let result = try await webView.evaluateJavaScript("""
                (() => {
                  const frame = document.querySelector('iframe[title="Book section 1"]');
                  const chapter = frame.contentDocument;
                  const heading = chapter.querySelector('h1');
                  const remote = chapter.querySelector('#remote');
                  heading.click();
                  chapter.querySelector('#external-link').click();
                  return {
                    text: heading.textContent.trim(), scripts: chapter.scripts.length,
                    handler: heading.hasAttribute('onclick'), executed: heading.hasAttribute('data-ran'),
                    sandboxed: frame.hasAttribute('sandbox') && !frame.sandbox.contains('allow-scripts'),
                    anchorIsEmpty: chapter.querySelector('#start').childNodes.length === 0,
                    css: frame.contentWindow.getComputedStyle(heading).letterSpacing,
                    localWidth: chapter.querySelector('#local').naturalWidth,
                    localFontLoaded: [...chapter.fonts].some(face => face.family === 'FixtureFace' && face.status === 'loaded'),
                    remoteURL: remote.src, remoteComplete: remote.complete, remoteWidth: remote.naturalWidth
                  };
                })()
                """)
            let values = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(values["text"] as? String, "Offline Book section 0")
            XCTAssertEqual(values["scripts"] as? Int, 0)
            XCTAssertEqual(values["handler"] as? Bool, false)
            XCTAssertEqual(values["executed"] as? Bool, false)
            XCTAssertEqual(values["sandboxed"] as? Bool, true)
            XCTAssertEqual(values["anchorIsEmpty"] as? Bool, true)
            XCTAssertEqual(values["css"] as? String, "3px")
            XCTAssertEqual(values["localWidth"] as? Int, 12)
            XCTAssertEqual(values["localFontLoaded"] as? Bool, true)
            XCTAssertEqual(values["remoteURL"] as? String, imageURL.absoluteString)
            XCTAssertEqual(values["remoteComplete"] as? Bool, true)
            XCTAssertEqual(values["remoteWidth"] as? Int, 0)
            _ = try await webView.evaluateJavaScript("document.querySelector('iframe').contentDocument.querySelector('#internal-link').click()")
            try await eventually("the internal link reaches the third section") {
                try await self.isFragmentVisible(in: webView, section: 2)
            }
            XCTAssertEqual(webView.url?.scheme, "epub-res")
            XCTAssertEqual(server.connectionCount, 1, "Only the positive control should reach loopback")
        }
    }

    @MainActor
    func testContentsAndPageThumbnailNavigation() async throws {
        try await withReader { reader, workspace in
            let sections = 250
            var thumbnailEvents: [(String, Int)] = []
            reader.thumbnailEvent = { thumbnailEvents.append(($0, $1)) }
            defer { reader.thumbnailEvent = nil }
            reader.open(try makeBook(in: workspace, title: "Sidebar Book", sections: sections))
            _ = try await reader.snapshot(page: 1)
            let webView = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            XCTAssertFalse(sidebar.isHidden, "Interactive previews open with the sidebar visible")
            let table = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSTableView }))
            let mode = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSSegmentedControl }))
            for (segment, name) in ["Contents", "Thumbnails"].enumerated() {
                XCTAssertTrue(mode.label(forSegment: segment)?.isEmpty ?? true)
                XCTAssertTrue(mode.image(forSegment: segment)?.isTemplate == true)
                XCTAssertEqual(mode.image(forSegment: segment)?.accessibilityDescription, name)
                XCTAssertEqual(mode.toolTip(forSegment: segment), name)
            }
            XCTAssertEqual(mode.selectedSegment, 1)
            XCTAssertGreaterThan(table.numberOfRows, 2)
            let window = try XCTUnwrap(reader.view.window)
            let down = try key(code: 125, function: NSDownArrowFunctionKey, window: window)
            XCTAssertFalse(sidebar.handleThumbnailArrow(down), "Opening a preview does not steal arrow keys")
            mode.selectedSegment = 0
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            reader.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(table.numberOfRows, 2)
            let pageLabel = try XCTUnwrap(descendant(of: sidebar) { view in
                (view as? NSTextField).flatMap { $0.stringValue.hasPrefix("1 of ") ? $0 : nil }
            })
            let list = try XCTUnwrap(table.enclosingScrollView)
            XCTAssertEqual(mode.frame.maxY, sidebar.bounds.maxY - 6, accuracy: 1)
            XCTAssertEqual(pageLabel.frame.minY, sidebar.bounds.minY + 6, accuracy: 1)
            XCTAssertLessThan(list.frame.maxY, mode.frame.minY)
            XCTAssertGreaterThan(list.frame.minY, pageLabel.frame.maxY)

            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await eventually("last TOC fragment renders") {
                try await self.isFragmentVisible(in: webView, section: sections - 1)
            }
            let end = try await bounds(in: webView)
            XCTAssertGreaterThan(end.scrollY, 0)
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await eventually("first TOC fragment renders again") {
                try await self.isFragmentVisible(in: webView, section: 0) && pageLabel.stringValue.hasPrefix("1 of ")
            }
            mode.selectedSegment = 1
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            XCTAssertIdentical(window.firstResponder, table, "Explicitly choosing Thumbnails focuses its list")
            reader.view.layoutSubtreeIfNeeded()
            _ = try await reader.snapshot(page: 1)
            try await eventually("all initially visible pages get thumbnails while reading page 1") {
                let rows = sidebar.thumbnailPages
                return rows.count > 1 && rows.allSatisfy { sidebar.hasThumbnail(for: $0) }
            }
            let firstLayoutKey = try await webView.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            XCTAssertFalse(try XCTUnwrap(firstLayoutKey).isEmpty)
            let start = try await bounds(in: webView)
            let distantRow = table.numberOfRows - 1
            XCTAssertGreaterThan(distantRow, 10)
            table.scrollRowToVisible(distantRow)
            let placeholder = try XCTUnwrap(table.view(atColumn: 0, row: distantRow, makeIfNecessary: true) as? NSTableCellView)
            XCTAssertEqual(placeholder.textField?.stringValue, "Page \(distantRow + 1)")
            XCTAssertNil(placeholder.imageView?.image)
            XCTAssertFalse(sidebar.hasThumbnail(for: distantRow + 1))
            try await eventually("the uncached distant row fills without navigation") {
                sidebar.hasThumbnail(for: distantRow + 1)
            }
            let browsed = try await bounds(in: webView)
            XCTAssertEqual(browsed.scrollY, start.scrollY, accuracy: 1)
            XCTAssertEqual(browsed.mounted, start.mounted)

            table.selectRowIndexes(IndexSet(integer: table.numberOfRows - 1), byExtendingSelection: false)
            try await eventually("selected page loads in the reader and updates the mark") {
                let count = table.numberOfRows
                let state = try await self.bounds(in: webView)
                return count > 1 && table.selectedRow == count - 1
                    && state.pending == nil && state.mounted.contains(sections - 1) && !state.mounted.contains(0)
                    && pageLabel.stringValue == "\(count) of \(count)" && abs(state.scrollY - (state.total - state.height)) <= 2
            }
            // Measurement on jump can change the final row number and clip.
            table.scrollRowToVisible(table.numberOfRows - 1)
            try await eventually("the visible final row fills after remeasurement") {
                sidebar.hasThumbnail(for: table.numberOfRows)
            }
            let last = try await bounds(in: webView)
            XCTAssertEqual(last.scrollY, last.total - last.height, accuracy: 2)
            XCTAssertTrue(last.mounted.contains(sections - 1))
            XCTAssertFalse(last.mounted.contains(0))
            XCTAssertEqual(pageLabel.stringValue, "\(table.numberOfRows) of \(table.numberOfRows)")
            XCTAssertEqual(pageLabel.frame.minY, sidebar.bounds.minY + 6, accuracy: 1, "The footer does not scroll with the list")

            // Force a front-cache miss, then browse a previously rendered row
            // while the reader remains at the end and its first chapter is evicted.
            sidebar.clearThumbnails()
            XCTAssertFalse(sidebar.hasThumbnail(for: 1))
            table.scrollRowToVisible(0)
            try await eventually("the first page is restored from disk without navigating") {
                thumbnailEvents.contains { $0 == ("cache-hit", 1) } && sidebar.hasThumbnail(for: 1)
            }
            let restored = try await bounds(in: webView)
            XCTAssertEqual(restored.scrollY, last.scrollY, accuracy: 1)
            XCTAssertEqual(restored.mounted, last.mounted)
            _ = try await webView.evaluateJavaScript("reader.reflow(1.25, false)")
            let reflowedKey = try await webView.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            XCTAssertNotEqual(reflowedKey, firstLayoutKey)
            try await eventually("the prior-layout thumbnail is invalidated") { !sidebar.hasThumbnail(for: 1) }
            let newCount = try await webView.evaluateJavaScript("reader.bounds().pages") as? Int
            let endPage = try XCTUnwrap(newCount)
            _ = try await webView.evaluateJavaScript("reader.page(" + String(endPage) + ")")
            try await eventually("the sidebar marks the end of the reflowed book") {
                table.selectedRow == table.numberOfRows - 1 && table.selectedRow > 0
            }

            XCTAssertIdentical(window.firstResponder, table)
            let up = try key(code: 126, function: NSUpArrowFunctionKey, window: window)
            let lastRow = table.selectedRow
            XCTAssertTrue(sidebar.handleThumbnailArrow(down))
            XCTAssertEqual(table.selectedRow, lastRow)
            XCTAssertTrue(sidebar.handleThumbnailArrow(up))
            XCTAssertEqual(table.selectedRow, lastRow - 1)
            XCTAssertTrue(window.makeFirstResponder(webView))
            XCTAssertFalse(sidebar.handleThumbnailArrow(up), "The reader must leave arrows alone outside the list")
            mode.selectedSegment = 0
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            XCTAssertFalse(sidebar.isHidden, "Switching modes keeps the sidebar visible")
            XCTAssertTrue(sidebar.focusList())
            XCTAssertFalse(sidebar.handleThumbnailArrow(down), "The Contents list does not consume thumbnail arrows")
        }
    }

    @MainActor
    func testThumbnailFailureDoesNotStallAndForegroundClickPreemptsTheRenderer() async throws {
        try await withReader { reader, workspace in
            var attempts: [Int] = []
            var blockedPage: Int?
            var cancelledPage: Int?
            var waiting = false
            reader.thumbnailTestRender = { page, _ in
                attempts.append(page)
                if page == 1 { throw CocoaError(.fileReadCorruptFile) }
                if page == blockedPage {
                    waiting = true
                    do { try await Task.sleep(for: .seconds(20)) }
                    catch { cancelledPage = page; throw error }
                }
                return NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
                    NSColor.blue.setFill(); rect.fill(); return true
                }
            }
            defer { reader.thumbnailTestRender = nil }
            reader.open(try makeBook(in: workspace, title: "Preempt Thumbnails", sections: 32))
            _ = try await reader.snapshotPageCount()
            let live = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let table = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSTableView }))
            try await eventually("failed row 1 does not stop page 2") { sidebar.hasThumbnail(for: 2) }
            XCTAssertFalse(sidebar.hasThumbnail(for: 1))
            XCTAssertEqual(attempts.filter { $0 == 1 }.count, 1)
            let far = table.numberOfRows - 1
            blockedPage = far + 1
            table.scrollRowToVisible(far)
            try await eventually("distant thumbnail is in flight") { waiting }
            table.selectRowIndexes(IndexSet(integer: far), byExtendingSelection: false)
            // Do not stand in for a second job after the first has been revoked.
            blockedPage = nil
            try await eventually("foreground jump cancels an in-flight thumbnail") {
                let state = try await self.bounds(in: live)
                return cancelledPage == far + 1 && state.mounted.contains(31) && state.pending == nil
            }
        }
    }

    @MainActor
    func testLateThumbnailRepliesCannotPublishOrRecreateAnOldPreviewCache() async throws {
        try await withReader { reader, workspace in
            let first = try makeBook(in: workspace, title: "Old thumbnails", sections: 9)
            let second = try makeBook(in: workspace, title: "New thumbnails", sections: 12)
            var parent = workspace.appendingPathComponent("old-cache")
            let oldParent = parent
            try FileManager.default.createDirectory(at: oldParent, withIntermediateDirectories: true)
            reader.makeThumbnailCache = { EPUBThumbnailDiskCache(parent: parent) }
            var phase = "before"
            var waiting: [String: CheckedContinuation<NSImage, Never>] = [:]
            var finished = Set<String>()
            var events: [(String, Int)] = []
            func bitmap(_ color: NSColor) -> NSImage {
                NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
                    color.setFill(); rect.fill(); return true
                }
            }
            let blue = bitmap(.blue), red = bitmap(.red)
            reader.thumbnailEvent = { events.append(($0, $1)) }
            reader.thumbnailTestRender = { number, _ in
                if number != 1 || phase == "after" { return blue }
                let id = phase
                let late = await withCheckedContinuation { waiting[id] = $0 }
                finished.insert(id)
                return late
            }
            defer {
                reader.stop()
                reader.thumbnailEvent = nil
                reader.thumbnailTestRender = nil
                for reply in waiting.values { reply.resume(returning: red) }
            }
            reader.open(first)
            try await eventually("an old-layout thumbnail is in flight") { waiting["before"] != nil }
            let live = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let initial = try await live.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            phase = "after"
            reader.view.appearance = NSAppearance(named: .darkAqua)
            try await eventually("appearance changes the layout key") {
                let current = try await live.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
                return current != nil && current != initial
            }
            waiting.removeValue(forKey: "before")?.resume(returning: red)
            try await eventually("new appearance produces the only accepted page 1 image") {
                finished.contains("before") && sidebar.hasThumbnail(for: 1)
            }
            XCTAssertEqual(events.filter { $0 == ("published", 1) }.count, 1)
            func privateDirectories(_ parent: URL) throws -> [String] {
                try FileManager.default.contentsOfDirectory(atPath: parent.path)
                    .filter { $0.hasPrefix("BookLook-thumbnails-") }
            }
            try await eventually("the accepted thumbnail is stored on disk") { try !privateDirectories(oldParent).isEmpty }

            phase = "replacement"
            _ = try await live.evaluateJavaScript("reader.reflow(1.35, true)")
            try await eventually("outgoing preview has a thumbnail in flight") { waiting["replacement"] != nil }
            parent = workspace.appendingPathComponent("new-cache")
            let newParent = parent
            try FileManager.default.createDirectory(at: newParent, withIntermediateDirectories: true)
            phase = "new"
            events.removeAll()
            reader.open(second)
            try await eventually("new preview is rendering with its own generation") { waiting["new"] != nil }
            try await eventually("replacement clears the outgoing cache") { try privateDirectories(oldParent).isEmpty }
            waiting.removeValue(forKey: "replacement")?.resume(returning: red)
            try await eventually("outgoing thumbnail callback returns late") { finished.contains("replacement") }
            XCTAssertFalse(sidebar.hasThumbnail(for: 1))
            XCTAssertTrue(events.allSatisfy { $0.0 != "published" && $0.0 != "cache-hit" })
            XCTAssertTrue(try privateDirectories(oldParent).isEmpty)

            reader.stop()
            waiting.removeValue(forKey: "new")?.resume(returning: red)
            try await eventually("a thumbnail sent after close is drained") { finished.contains("new") }
            XCTAssertFalse(sidebar.hasThumbnail(for: 1))
            XCTAssertTrue(try privateDirectories(newParent).isEmpty)
        }
    }

    @MainActor
    func testFocusedThumbnailArrowsCrossAChapterBoundary() async throws {
        try await withReader { reader, workspace in
            reader.open(try makeBook(in: workspace, title: "Arrow navigation", sections: 40))
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let table = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSTableView }))
            let window = try XCTUnwrap(reader.view.window)
            XCTAssertTrue(sidebar.focusList())
            let up = try key(code: 126, function: NSUpArrowFunctionKey, window: window)
            let down = try key(code: 125, function: NSDownArrowFunctionKey, window: window)
            XCTAssertEqual(table.selectedRow, 0)
            XCTAssertTrue(sidebar.handleThumbnailArrow(up))
            XCTAssertEqual(table.selectedRow, 0, "First page does not wrap")
            var chapter = 0
            for _ in 0..<8 {
                let before = try await bounds(in: browser)
                XCTAssertTrue(sidebar.handleThumbnailArrow(down))
                try await eventually("arrow step moves the reading pane") {
                    let state = try await self.bounds(in: browser)
                    return state.pending == nil && state.scrollY > before.scrollY + 1
                }
                chapter = try await bounds(in: browser).anchor.index
                if chapter > 0 { break }
            }
            XCTAssertGreaterThan(chapter, 0, "Arrow navigation crosses from the first chapter to the next")
        }
    }


    @MainActor
    func testContentsTracksChapterAndFragmentSharingOneFile() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Shared TOC", sections: 40)
            let nav = """
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
                  <head><title>Contents</title></head><body><nav epub:type="toc"><ol>
                    <li><a href="Text/0.xhtml">Part I</a></li>
                    <li><a href="Text/20.xhtml">Part II</a><ol>
                      <li><a href="Text/20.xhtml#subheading">Subheading</a></li>
                    </ol></li>
                  </ol></nav></body>
                </html>
                """
            try Data(nav.utf8).write(to: book.appendingPathComponent("OPS/nav.xhtml"))
            let part = book.appendingPathComponent("OPS/Text/20.xhtml")
            let source = try String(contentsOf: part, encoding: .utf8).replacingOccurrences(
                of: "</body>", with: #"<h2 id="subheading">Subheading</h2><p>More of Part II</p></body>"#)
            try Data(source.utf8).write(to: part)
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let webView = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let mode = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? NSSegmentedControl }))
            mode.selectedSegment = 0
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            reader.view.layoutSubtreeIfNeeded()
            let table = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? NSTableView }))
            XCTAssertEqual(table.numberOfRows, 3)
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await eventually("Part II opens and stays selected") {
                let current = try await self.bounds(in: webView)
                let visible = try await self.isFragmentVisible(in: webView, section: 20)
                return current.pending == nil && current.anchor.index == 20 && visible && table.selectedRow == 1
            }
            table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            try await eventually("the selected subheading is at the top and marked") {
                let y = try await webView.evaluateJavaScript("""
                    (() => {
                      const frame = document.querySelector('iframe[title="Book section 21"]');
                      const heading = frame?.contentDocument?.getElementById('subheading');
                      return heading ? frame.getBoundingClientRect().top + heading.getBoundingClientRect().top : null;
                    })()
                    """) as? Double
                return (y.map { abs($0) <= 2 } == true) && table.selectedRow == 2
            }
            _ = try await webView.evaluateJavaScript("scrollBy(0, -60)")
            try await eventually("scrolling back in the same file remarks Part II") { table.selectedRow == 1 }
            _ = try await webView.evaluateJavaScript("scrollBy(0, 120)")
            try await eventually("scrolling forward in the same file remarks the subheading") { table.selectedRow == 2 }
        }
    }

    @MainActor
    func testOversizedSpineEntryPreservesFarFragmentsAndRelativeResources() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Oversized Book", sections: 1)
            // The streaming splitter emits UTF-8 even for a spine item declared as HTML.
            let opf = book.appendingPathComponent("OPS/book.opf")
            let package = try String(contentsOf: opf, encoding: .utf8).replacingOccurrences(
                of: #"href="Text/0.xhtml" media-type="application/xhtml+xml""#,
                with: #"href="Text/0.xhtml" media-type="text/html""#)
            try Data(package.utf8).write(to: opf)
            let chapter = """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Oversized</title>
                <link rel="stylesheet" href="../Styles/main.css"/></head><body><section id="wrapper">
                <h1 id="start">First heading</h1><p><a id="forward" href="#finish">Forward</a></p>
                \(String(repeating: "<p>" + String(repeating: "A kite flew over the lake. ", count: 6) + "</p>\n", count: 26_000))
                <h1 id="finish">Final heading</h1><p id="dialogue">“Hello,” she said. It’s a café — 日本語.</p>
                <img id="mark" src="../Images/mark.svg"/>
                <a id="back" href="0.xhtml#start">Back</a>
                </section></body></html>
                """
            XCTAssertGreaterThan(chapter.utf8.count, EPUBChapterWindows.inlineLimit)
            try Data(chapter.utf8).write(to: book.appendingPathComponent("OPS/Text/0.xhtml"))
            let nav = book.appendingPathComponent("OPS/nav.xhtml")
            let toc = try String(contentsOf: nav, encoding: .utf8).replacingOccurrences(of: "#start\">End", with: "#finish\">End")
            try Data(toc.utf8).write(to: nav)

            reader.open(book, showsSidebar: false)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let table = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSTableView }))
            func activate(_ id: String) async throws {
                let found = try await browser.evaluateJavaScript("""
                    (() => {
                      for (const frame of document.querySelectorAll('iframe')) {
                        const link = frame.contentDocument?.getElementById('\(id)');
                        if (link) { link.click(); return true; }
                      }
                      return false;
                    })()
                    """)
                XCTAssertEqual(found as? Bool, true)
            }
            try await activate("forward")
            try await eventually("the last window and its assets load after a same-file link") {
                let result = try await browser.evaluateJavaScript("""
                    Array.from(document.querySelectorAll('iframe')).some(frame => {
                      const doc = frame.contentDocument, end = doc?.getElementById('finish');
                      return end && doc.getElementById('mark')?.naturalWidth === 12
                        && doc.getElementById('dialogue')?.textContent.trim() === '“Hello,” she said. It’s a café — 日本語.'
                        && doc.defaultView.getComputedStyle(end).letterSpacing === '3px'
                        && frame.getBoundingClientRect().top + end.getBoundingClientRect().top < innerHeight;
                    })
                    """)
                return result as? Bool == true
            }
            let last = try await bounds(in: browser)
            XCTAssertGreaterThan(last.anchor.index, 10)
            XCTAssertTrue(last.mounted.allSatisfy { $0 > 10 })
            try await activate("back")
            try await eventually("the relative same-file link returns to the first window") {
                try await self.isFragmentVisible(in: browser, section: 0)
            }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await eventually("the TOC fragment jumps back to the far window and stays selected") {
                let state = try await self.bounds(in: browser)
                return state.anchor.index > 10 && state.pending == nil && table.selectedRow == 1
            }
            _ = try await reader.snapshot(page: reader.snapshotPageCount())
        }
    }

    @MainActor
    func testOversizedChaptersStageOnlyAtTheReadingTarget() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Lazy oversized chapters", sections: 6)
            let text = book.appendingPathComponent("OPS/Text")
            // These entries must never be opened before the reader visits them.
            // Use large, invalid XHTML so even a speculative split fails the test.
            for index in [2, 3] {
                try Data(repeating: 0, count: EPUBChapterWindows.inlineLimit + 1)
                    .write(to: text.appendingPathComponent("\(index).xhtml"))
            }
            let paragraphs = String(repeating: "<p>" + String(repeating: "A kite flew over the lake. ", count: 6) + "</p>\n",
                                    count: 26_000)
            let far = """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Far</title></head><body>
                  <h1 id="opening">Start of distant oversized chapter</h1>
                  \(paragraphs)<h1 id="finish">End of distant oversized chapter</h1>
                </body></html>
                """
            XCTAssertGreaterThan(far.utf8.count, EPUBChapterWindows.inlineLimit)
            try Data(far.utf8).write(to: text.appendingPathComponent("5.xhtml"))
            let nav = book.appendingPathComponent("OPS/nav.xhtml")
            let toc = try String(contentsOf: nav, encoding: .utf8).replacingOccurrences(of: "5.xhtml#start", with: "5.xhtml#finish")
            try Data(toc.utf8).write(to: nav)

            reader.open(book)
            let estimatedCount = try await reader.snapshotPageCount()
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let mode = sidebar.modeControl
            mode.selectedSegment = 0
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            let table = try XCTUnwrap(descendant(of: sidebar, matching: { $0 as? NSTableView }))
            let startup = try await browser.evaluateJavaScript("reader.bounds().expandedSpines") as? [Int]
            XCTAssertEqual(startup, [])

            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await eventually("only the destination is split and the final fragment is shown") {
                let result = try await browser.evaluateJavaScript("""
                    reader.bounds().expandedSpines.join() === '5' && Array.from(document.querySelectorAll('iframe')).some(frame => {
                      const heading = frame.contentDocument?.getElementById('finish');
                      const y = heading && frame.getBoundingClientRect().top + heading.getBoundingClientRect().top;
                      return heading && y >= -2 && y < innerHeight;
                    })
                    """)
                return result as? Bool == true && table.selectedRow == 1
            }
            _ = try await reader.snapshot(page: estimatedCount)
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await eventually("the original spine index still jumps to the beginning") {
                try await self.isFragmentVisible(in: browser, section: 0) && table.selectedRow == 0
            }
            let expanded = try await browser.evaluateJavaScript("reader.bounds().expandedSpines") as? [Int]
            XCTAssertEqual(expanded, [5])
        }
    }


    @MainActor
    func testAdjacentOversizedChaptersRenderAcrossScratchEviction() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Oversized seam", sections: 6)
            let paragraph = "<p>" + String(repeating: "A kite flew over the lake. ", count: 6) + "</p>\n"
            let paragraphs = String(repeating: paragraph, count: 26_000)
            for index in [2, 3] {
                let chapter = """
                    <html><head><title>Long \(index)</title></head><body>
                      <h1 id="opening-\(index)">Opening \(index)</h1>
                      \(paragraphs)<p id="ending-\(index)">Ending \(index)</p>
                    </body></html>
                    """
                XCTAssertGreaterThan(chapter.utf8.count, EPUBChapterWindows.inlineLimit)
                try Data(chapter.utf8).write(to: book.appendingPathComponent("OPS/Text/\(index).xhtml"))
            }
            // Force the production scratch-eviction path on these small fixtures.
            reader.makeWindowCache = { EPUBWindowCache(retainedBytesBeforeStaging: 0) }
            reader.open(book, showsSidebar: false)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            _ = try await browser.callAsyncJavaScript("reader.jumpSpine(2, 'ending-2', null)", arguments: [:], in: nil, in: .page)
            try await eventually("both sides of the oversized seam are visible") {
                let result = try await browser.evaluateJavaScript("""
                    ['ending-2', 'opening-3'].every(id => Array.from(document.querySelectorAll('iframe')).some(frame => {
                      const node = frame.contentDocument?.getElementById(id);
                      if (!node) return false;
                      const rect = node.getBoundingClientRect(), top = frame.getBoundingClientRect().top;
                      return rect.bottom + top > 0 && rect.top + top < innerHeight;
                    }))
                    """)
                return result as? Bool == true
            }
            _ = try await browser.callAsyncJavaScript("reader.jumpSpine(0, null, null)", arguments: [:], in: nil, in: .page)
            try await eventually("no oversized frames remain mounted") {
                try await self.isFragmentVisible(in: browser, section: 0)
            }
            _ = try await browser.callAsyncJavaScript("reader.jumpSpine(2, null, null)", arguments: [:], in: nil, in: .page)
            try await eventually("a cold frame revisits an evicted chapter") {
                let result = try await browser.evaluateJavaScript("""
                    Array.from(document.querySelectorAll('iframe')).some(frame =>
                      frame.contentDocument?.getElementById('opening-2') && Math.abs(frame.getBoundingClientRect().top) < 4)
                    """)
                return result as? Bool == true
            }
        }
    }


    @MainActor
    func testTallSnapshotFillsTheViewportWithShortChapters() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Short chapters", sections: 60)
            for index in 0..<60 {
                let chapter = "<html><head><title>Short</title></head><body><p>\(index)</p></body></html>"
                try Data(chapter.utf8).write(to: book.appendingPathComponent("OPS/Text/\(index).xhtml"))
            }
            let window = try XCTUnwrap(reader.view.window)
            window.setContentSize(NSSize(width: 800, height: 1_750))
            reader.open(book, showsSidebar: false)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let fullyCovered = try await browser.evaluateJavaScript("""
                (() => {
                  const { mounted, height } = reader.bounds();
                  const visible = mounted.filter(entry => entry[3] < height && entry[3] + entry[2] > 0);
                  return visible.length > 16 && visible.every(entry => entry[4] != null) &&
                    Math.max(...visible.map(entry => entry[3] + entry[2])) >= height - 1;
                })()
                """)
            XCTAssertEqual(fullyCovered as? Bool, true)
        }
    }

    @MainActor
    func testSnapshotDoesNotExplicitlyDecodeImagesOutsideTheViewport() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Many images", sections: 2)
            let figures = (0..<48).map { index in
                """
                <p><img src="../Images/mark.svg?item=\(index)" width="200" height="190" alt="Figure \(index)"/></p>
                """
            }.joined()
            let chapter = "<html><head><title>Many images</title></head><body>\(figures)</body></html>"
            try Data(chapter.utf8).write(to: book.appendingPathComponent("OPS/Text/0.xhtml"))
            reader.open(book, showsSidebar: false)
            _ = try await reader.snapshotPageCount()
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            try await eventually("the image-heavy chapter is mounted") {
                let ready = try await browser.evaluateJavaScript("document.querySelector('iframe')?.contentDocument?.images.length === 48")
                return ready as? Bool == true
            }
            _ = try await browser.evaluateJavaScript("""
                (() => {
                  const child = document.querySelector('iframe').contentDocument;
                  window.decodedForSnapshot = [];
                  for (const [index, image] of Array.from(child.images).entries()) {
                    const decode = image.decode.bind(image);
                    image.decode = () => { window.decodedForSnapshot.push(index); return decode(); };
                  }
                  return true;
                })()
                """)
            _ = try await reader.snapshot(page: 1)
            let decoded = try await browser.evaluateJavaScript("window.decodedForSnapshot") as? [Int]
            XCTAssertTrue(try XCTUnwrap(decoded).contains(0))
            XCTAssertTrue(try XCTUnwrap(decoded).allSatisfy { $0 < 4 })
        }
    }


    @MainActor
    func testScrollbarAndSnapshotsReachPastWebKitHeightLimit() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Huge logical range", sections: 24)
            // Keep valid neighbors at both ends. Because the middle entries
            // are invalid, any accidental staging fails the test.
            for index in 3..<21 {
                let path = book.appendingPathComponent("OPS/Text/\(index).xhtml")
                let handle = try FileHandle(forWritingTo: path)
                try handle.truncate(atOffset: 30 << 20)
                try handle.close()
            }
            reader.open(book, showsSidebar: false)
            let pageCount = try await reader.snapshotPageCount()
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let physicalHeight = try await browser.evaluateJavaScript("document.documentElement.scrollHeight") as? Double
            let first = try await bounds(in: browser)
            XCTAssertGreaterThan(first.total, 33_554_432)
            XCTAssertLessThan(try XCTUnwrap(physicalHeight), 9_000_000)

            _ = try await browser.evaluateJavaScript("scrollTo(0, document.documentElement.scrollHeight)")
            try await eventually("the physical scrollbar reaches the final logical content") {
                let state = try await self.bounds(in: browser)
                return state.anchor.index == 23 && state.pending == nil
            }
            _ = try await reader.snapshot(page: pageCount)
            let text = try await heading(in: browser, section: 23)
            XCTAssertEqual(text, "Huge logical range section 23")
            let expanded = try await browser.evaluateJavaScript("reader.bounds().expandedSpines") as? [Int]
            XCTAssertEqual(expanded, [])
        }
    }


    @MainActor
    func testScrollbarReachesUnloadedSectionsWithoutATOC() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "No contents", sections: 240)
            try FileManager.default.removeItem(at: book.appendingPathComponent("OPS/nav.xhtml"))
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
            let mode = sidebar.modeControl
            mode.selectedSegment = 0
            XCTAssertTrue(mode.sendAction(try XCTUnwrap(mode.action), to: mode.target))
            let indicator = try XCTUnwrap(descendant(of: sidebar) {
                ($0 as? NSTextField).flatMap { $0.stringValue.hasPrefix("1 of ") ? $0 : nil }
            })
            let table = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? NSTableView }))
            XCTAssertEqual(table.numberOfRows, 0)
            _ = try await browser.evaluateJavaScript("scrollTo(0, document.documentElement.scrollHeight * 0.78)")
            try await eventually("direct scrollbar offset loads a distant section") {
                let state = try await self.bounds(in: browser)
                return state.anchor.index > 140 && state.anchor.index < 220 &&
                    state.mounted.allSatisfy { $0 > 140 } && state.mounted.count <= 16
            }
            _ = try await browser.evaluateJavaScript("scrollTo(0, document.documentElement.scrollHeight)")
            try await eventually("the last section is mounted and the final page is marked") {
                let state = try await self.bounds(in: browser)
                return abs(state.scrollY - (state.total - state.height)) <= 2 && state.mounted.contains(239)
                    && indicator.stringValue == "\(state.pages) of \(state.pages)"
            }
            _ = try await browser.evaluateJavaScript("scrollTo(0, 0)")
            try await eventually("the first page is marked again") {
                let state = try await self.bounds(in: browser)
                return state.scrollY == 0 && state.mounted.contains(0) && indicator.stringValue.hasPrefix("1 of ")
            }
        }
    }

    @MainActor
    func testLateImageKeepsVisibleTextInPlace() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Late image", sections: 3)
            let url = book.appendingPathComponent("OPS/Text/1.xhtml")
            let prose = String(repeating: "<p>The next line has enough text to anchor the reading position.</p>", count: 28)
            let chapter = """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Late image</title></head>
                <body><img id="late" style="width: 420px; display: none;"/>\(prose)
                <p id="pin">A paragraph to hold in place while the late image loads above it.</p>
                \(prose)</body></html>
                """
            try Data(chapter.utf8).write(to: url)
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let yScript = """
                (() => {
                  const frame = document.querySelector('iframe[title="Book section 2"]');
                  const pin = frame?.contentDocument?.getElementById('pin');
                  return pin ? frame.getBoundingClientRect().top + pin.getBoundingClientRect().top : null;
                })()
                """
            _ = try await browser.evaluateJavaScript("reader.jump(1, 0, 'pin')")
            try await eventually("the anchor paragraph is at the viewport top") {
                let y = try await browser.evaluateJavaScript(yScript) as? Double
                return y.map { abs($0) <= 2 } == true
            }
            let before = try await bounds(in: browser)
            _ = try await browser.evaluateJavaScript("""
                (() => {
                  const img = document.querySelector('iframe[title="Book section 2"]').contentDocument.getElementById('late');
                  img.src = '../Images/mark.svg';
                  img.style.display = 'block';
                })()
                """)
            try await eventually("the image is measured without moving the anchor paragraph") {
                let state = try await self.bounds(in: browser)
                let y = try await browser.evaluateJavaScript(yScript) as? Double
                return state.total > before.total + 240 && state.scrollY > before.scrollY + 240
                    && y.map { abs($0) <= 3 } == true
            }
        }
    }

    @MainActor
    func testDocumentKeysZoomAndDarkAppearanceDoNotLosePosition() async throws {
        try await withReader { reader, workspace in
            reader.open(try makeBook(in: workspace, title: "Reading keys", sections: 40))
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let window = try XCTUnwrap(reader.view.window)
            func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags) throws {
                browser.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            }
            let pageDown = String(try XCTUnwrap(UnicodeScalar(NSPageDownFunctionKey)))
            let pageUp = String(try XCTUnwrap(UnicodeScalar(NSPageUpFunctionKey)))
            try press(121, pageDown, .function)
            try await eventually("Page Down moves one viewport") {
                let state = try await self.bounds(in: browser)
                return abs(state.scrollY - state.height) <= 2
            }
            try press(116, pageUp, .function)
            try await eventually("Page Up returns to the start") { try await self.bounds(in: browser).scrollY == 0 }
            _ = try await browser.evaluateJavaScript("reader.jump(18, 0.38)")
            try await eventually("a middle position is mounted") {
                let state = try await self.bounds(in: browser)
                return state.anchor.index == 18 && state.pending == nil
            }
            let original = try await bounds(in: browser)
            let font = "getComputedStyle(document.querySelector('iframe[title=\"Book section 19\"]').contentDocument.documentElement).fontSize"
            let column = #"getComputedStyle(document.querySelector('iframe[title="Book section 19"]').contentDocument.body).maxInlineSize"#
            let initialFont = try await browser.evaluateJavaScript(font) as? String
            let initialColumn = try await browser.evaluateJavaScript(column) as? String
            XCTAssertEqual(initialFont, "20px")
            XCTAssertEqual(initialColumn, "784px")
            let separateThemeRules = try await browser.evaluateJavaScript("""
                (() => {
                  const doc = document.querySelector('iframe[title="Book section 19"]').contentDocument;
                  return Array.from(doc.querySelectorAll('style')).some(style => {
                    const rules = Array.from(style.sheet?.cssRules ?? []);
                    return rules.some(rule => rule.selectorText === ':root' && rule.style.fontSize === '20px')
                        && rules.some(rule => rule.selectorText === 'body' && rule.style.maxInlineSize);
                  });
                })()
                """) as? Bool
            XCTAssertEqual(separateThemeRules, true, "The root and chapter layout must parse as separate CSS rules")
            try press(24, "=", .command)
            try await eventually("Command-Plus changes size without losing the middle section") {
                let size = try await browser.evaluateJavaScript(font) as? String
                let state = try await self.bounds(in: browser)
                return size != "20px" && state.anchor.index == 18 && state.pages != original.pages
            }
            try press(29, "0", .command)
            try await eventually("Command-Zero restores the default font size") {
                let size = try await browser.evaluateJavaScript(font) as? String
                let width = try await browser.evaluateJavaScript(column) as? String
                return size == "20px" && width == "784px"
            }
            reader.view.appearance = NSAppearance(named: .darkAqua)
            try await eventually("the middle section follows dark appearance") {
                let value = try await browser.evaluateJavaScript("""
                    document.querySelector('iframe[title="Book section 19"]').contentDocument.documentElement.style.colorScheme
                    """)
                // The shell sets the scheme on its root; the frame uses an injected stylesheet.
                let shell = try await browser.evaluateJavaScript("document.documentElement.style.colorScheme")
                let state = try await self.bounds(in: browser)
                return value is String && shell as? String == "dark" && state.anchor.index == 18
            }
            try browser.keyDown(with: key(code: 119, function: NSEndFunctionKey, window: window))
            try await eventually("End reaches the last page") {
                let state = try await self.bounds(in: browser)
                return abs(state.scrollY - (state.total - state.height)) <= 2 && state.mounted.contains(39)
            }
            try browser.keyDown(with: key(code: 115, function: NSHomeFunctionKey, window: window))
            try await eventually("Home returns to the first page") { try await self.bounds(in: browser).scrollY == 0 }
        }
    }

    @MainActor
    func testQuickLookAdapterLetsHostResizeEPUBViewport() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let book = try makeBook(in: workspace, title: "Resizable Book", sections: 40)
        let opf = book.appendingPathComponent("OPS/book.opf")
        let manifest = try String(contentsOf: opf, encoding: .utf8).replacingOccurrences(
            of: "</manifest>", with: #"<item id="cover" href="cover.svg" properties="cover-image" media-type="image/svg+xml"/></manifest>"#)
        try Data(manifest.utf8).write(to: opf)
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 900"/>"#.utf8)
            .write(to: book.appendingPathComponent("OPS/cover.svg"))

        _ = NSApplication.shared
        let adapter = PreviewViewController()
        #if DEBUG
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        adapter.testDisplayCandidates = { (display, nil, nil) }
        adapter.makePreview = { _ in
            let reader = EPUBPreviewController()
            reader.testInspectCover = { _, _, _ in CGSize(width: 1600, height: 900) }
            return .epub(reader)
        }
        #endif
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 560))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // Supply explicit host dimensions, as a remote preview host would.
        // Otherwise this local window can size itself from the controller’s hint.
        let hostWidth = host.widthAnchor.constraint(equalToConstant: host.bounds.width)
        let hostHeight = host.heightAnchor.constraint(equalToConstant: host.bounds.height)
        let root = adapter.view
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        NSLayoutConstraint.activate([
            hostWidth, hostHeight,
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            root.topAnchor.constraint(equalTo: host.topAnchor),
            root.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        try await adapter.preparePreviewOfFile(at: book)
        host.layoutSubtreeIfNeeded()
        let reader = try XCTUnwrap(adapter.children.first as? EPUBPreviewController)
        defer {
            reader.stop()
            adapter.view.removeFromSuperview()
            window.close()
        }

        let preference = adapter.preferredContentSize
        #if DEBUG
        XCTAssertEqual(preference, EPUBPreviewController.quickLookContentSize(cover: CGSize(width: 1600, height: 900), display: display))
        #endif
        _ = try await reader.snapshotPageCount()
        let webView = try XCTUnwrap(descendant(of: adapter.view, matching: { $0 as? WKWebView }))
        let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
        XCTAssertFalse(sidebar.isHidden)
        #if DEBUG
        XCTAssertGreaterThan(preference.width - sidebar.bounds.width, preference.height)
        #endif
        try await eventually("preview begins on the first spine item, not the cover asset") {
            let position = try await self.bounds(in: webView)
            return position.scrollY == 0 && position.anchor.index == 0 && position.mounted.contains(0)
        }
        _ = try await webView.evaluateJavaScript("reader.jump(16, 0.35)")
        try await eventually("a middle section is mounted") {
            let position = try await self.bounds(in: webView)
            return position.anchor.index == 16 && position.pending == nil
        }
        let original = try await bounds(in: webView)
        XCTAssertEqual(original.width, 800 - sidebar.bounds.width, accuracy: 1)
        XCTAssertEqual(original.height, 560, accuracy: 1)

        for size in [NSSize(width: 440, height: 390), NSSize(width: 950, height: 710),
                     NSSize(width: 640, height: 1003)] {
            hostWidth.constant = size.width
            hostHeight.constant = size.height
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, size)
            XCTAssertEqual(root.bounds.size, size)
            XCTAssertEqual(adapter.preferredContentSize, preference)
            XCTAssertEqual(reader.view.frame.size, size)
            XCTAssertEqual(webView.bounds.height, size.height, accuracy: 1, "The reading pane has no top bar")
            XCTAssertEqual(sidebar.bounds.height, size.height, accuracy: 1)
            XCTAssertEqual(sidebar.convert(sidebar.bounds, to: reader.view).minX, reader.view.bounds.minX, accuracy: 1)
            do {
                try await eventually("the EPUB viewport follows the host at \(size)") {
                    let position = try await self.bounds(in: webView)
                    return abs(position.width - (size.width - sidebar.bounds.width)) <= 1
                        && abs(position.height - webView.bounds.height) <= 1
                        && position.anchor.index == original.anchor.index
                        && position.pages != original.pages
                }
            } catch {
                let latest = try await bounds(in: webView)
                XCTFail("AppKit: host \(host.bounds), root \(adapter.view.bounds), child \(reader.view.frame), browser \(webView.bounds); WebKit: \(latest); original \(original)")
                throw error
            }
        }
    }

    @MainActor
    func testThumbnailTargetsUseLiveMappingWithoutMovingTheReader() async throws {
        try await withReader { reader, workspace in
            let book = try makeBook(in: workspace, title: "Page slices", sections: 32)
            reader.open(book)
            _ = try await reader.snapshot(page: 1)
            let browser = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            let before = try await bounds(in: browser)
            let far = before.pages / 2
            XCTAssertGreaterThan(far, 5)
            let report = try await browser.evaluateJavaScript("""
                JSON.stringify({
                  before: reader.bounds(),
                  targets: reader.thumbnailTargets([0, 1, 2, \(far), \(before.pages), \(before.pages + 1)]),
                  after: reader.bounds()
                })
                """)
            let data = Data(try XCTUnwrap(report as? String).utf8)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let original = try XCTUnwrap(fields["before"] as? NSDictionary)
            XCTAssertEqual(original, fields["after"] as? NSDictionary)
            let targets = try XCTUnwrap(fields["targets"] as? [Any])
            XCTAssertTrue(targets[0] is NSNull)
            XCTAssertTrue(targets[5] is NSNull)
            let first = try XCTUnwrap(targets[1] as? [String: Any])
            let neighbor = try XCTUnwrap(targets[2] as? [String: Any])
            let distant = try XCTUnwrap(targets[3] as? [String: Any])
            let last = try XCTUnwrap(targets[4] as? [String: Any])
            let firstKey = try XCTUnwrap(first["key"] as? String)
            let distantKey = try XCTUnwrap(distant["key"] as? String)
            XCTAssertEqual(first["fraction"] as? Double, 0)
            XCTAssertNotEqual(firstKey, neighbor["key"] as? String)
            XCTAssertFalse(before.mounted.contains(try XCTUnwrap(distant["index"] as? Int)))
            XCTAssertEqual(last["end"] as? Bool, true)
            XCTAssertEqual((last["parts"] as? [[String: Any]])?.last?["spine"] as? Int, 31)

            // Across the book, at least one estimated screenful crosses a chapter boundary.
            let crossing = try await browser.evaluateJavaScript("""
                reader.thumbnailTargets(Array.from({length: \(before.pages)}, (_, i) => i + 1))
                  .some(t => t?.parts.length > 1 && t.parts[0].top <= 0 && t.parts[1].top > 0)
                """)
            XCTAssertEqual(crossing as? Bool, true)

            _ = try await browser.evaluateJavaScript("""
                const box = document.querySelector('iframe').contentDocument.createElement('div');
                box.style.height = '500px'; document.querySelector('iframe').contentDocument.body.append(box);
                """)
            try await eventually("the distant row gets a new identity after live measurement") {
                let key = try await browser.evaluateJavaScript("reader.thumbnailTargets([\(far)])[0]?.key")
                return (key as? String).map { $0 != distantKey } ?? false
            }
            let remeasuredFirst = try await browser.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            _ = try await browser.evaluateJavaScript("reader.page(\(before.pages))")
            try await eventually("page 1 is unmounted after navigating away") {
                let current = try await self.bounds(in: browser)
                return current.pending == nil && !current.mounted.contains(0)
            }
            let unmountedFirst = try await browser.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            XCTAssertNotNil(remeasuredFirst)
            XCTAssertEqual(unmountedFirst, remeasuredFirst)

            _ = try await browser.evaluateJavaScript("reader.reflow(1.25, false)")
            let zoomed = try await browser.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            XCTAssertNotEqual(zoomed, unmountedFirst)
            _ = try await browser.evaluateJavaScript("reader.reflow(1.25, true)")
            let dark = try await browser.evaluateJavaScript("reader.thumbnailTargets([1])[0].key") as? String
            XCTAssertNotEqual(dark, zoomed)
            let window = try XCTUnwrap(reader.view.window)
            window.setContentSize(NSSize(width: before.width + 330, height: before.height + 70))
            reader.view.layoutSubtreeIfNeeded()
            try await eventually("thumbnail identity follows the resized layout") {
                let key = try await browser.evaluateJavaScript("reader.thumbnailTargets([1])[0].key")
                return (key as? String).map { $0 != dark } ?? false
            }
        }
    }

    @MainActor
    func testIndependentThumbnailSliceCapturesDistantChaptersAndBoundedOversizedParts() async throws {
        try await withReader { reader, workspace in
            let file = try makeBook(in: workspace, title: "Thumbnail Slices", sections: 7)
            func write(_ index: Int, _ body: String) throws {
                try Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Slice</title></head><body>\(body)</body></html>".utf8)
                    .write(to: file.appendingPathComponent("OPS/Text/\(index).xhtml"))
            }
            func block(_ color: String, _ height: Int) -> String {
                "<div style=\"height:\(height)px;background:\(color)\">Fixture text</div>"
            }
            try write(0, block("#ff0000", 1100))
            let blocked = try LoopbackImageServer()
            defer { blocked.listener.cancel() }
            try await eventually("loopback fixture ready") { blocked.listener.port != nil }
            let port = try XCTUnwrap(blocked.listener.port)
            try write(3, block("#0000ff", 180) + """
                <script>document.body.innerHTML = 'script ran';</script>
                <img src="http://127.0.0.1:\(port.rawValue)/image"/><img src="../../../outside.svg"/>
                """)
            try write(4, block("#ff0000", 700))
            let padding = String(repeating: "x", count: 1600)
            try write(5, String(repeating: "<div data-pad=\"\(padding)\" style=\"height:12px;background:#00ff00\">big</div>",
                                count: 2750))
            try write(6, block("#0000ff", 180))
            reader.open(file, showsSidebar: false)
            _ = try await reader.snapshot(page: 1)
            let live = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? WKWebView }))
            try await eventually("initial chapter geometry settles") { try await self.bounds(in: live).mounted == [0] }
            let foreground = try await bounds(in: live)
            let package = try EPUBPackage.open(file)
            let plan = try EPUBRenderPlan(package: package, isCancelled: { false })
            XCTAssertTrue(plan.sections[5].oversized)
            let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "BookLookOffline-v1", encodedContentRuleList: EPUBSchemeHandler.offlineRulesJSON)
            let rules = try XCTUnwrap(compiled)
            let reads = ThumbnailReadTrace()
            let renderer = EPUBThumbnailRenderer(file: file, package: package, plan: plan, rules: rules) { url, token in
                TracedThumbnailSource(base: try openEPUBSource(url, isCancelled: { token.isCancelled }), trace: reads)
            }
            defer { renderer.stop() }
            func target(_ index: Int, fraction: Double = 0, end: Bool = false) -> EPUBThumbnailTarget {
                .init(key: "fixture", layout: 0, index: index, width: Int(foreground.width), height: Int(foreground.height),
                      zoom: 1, dark: false, fraction: fraction, end: end,
                      parts: [.init(spine: index, part: -1, top: 0, height: 500)])
            }
            func check(_ image: NSImage, y: Double, color: Int) throws {
                let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let rep = NSBitmapImageRep(cgImage: cg)
                let pixel = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: Int(y * Double(rep.pixelsHigh)))?.usingColorSpace(.sRGB))
                for (index, component) in [pixel.redComponent, pixel.greenComponent, pixel.blueComponent].enumerated() {
                    if index == color { XCTAssertGreaterThan(component, 0.8, "\(pixel) at \(y)") }
                    else { XCTAssertLessThan(component, 0.25, "\(pixel) at \(y)") }
                }
            }
            let seam = try await renderer.render(target(3))
            try check(seam, y: 0.15, color: 2)
            try check(seam, y: 0.75, color: 0)
            XCTAssertEqual(reads.chapters, ["OPS/Text/3.xhtml", "OPS/Text/4.xhtml"])
            XCTAssertEqual(blocked.connectionCount, 0)
            XCTAssertFalse(reads.paths.contains(where: { $0.contains("outside.svg") }))
            let oversized = try await renderer.render(target(5, fraction: 0.61))
            try check(oversized, y: 0.39, color: 1)
            let end = try await renderer.render(target(6, end: true))
            try check(end, y: 0.79, color: 2)
            try check(end, y: 0.35, color: 1)
            let after = try await bounds(in: live)
            XCTAssertEqual(after.mounted, foreground.mounted)
            XCTAssertEqual(after.scrollY, foreground.scrollY)
            XCTAssertEqual(after.pages, foreground.pages)
            XCTAssertEqual(EPUBThumbnailRenderer.resolve(fraction: 0.25, weights: [1, 3]).part, 1)
            XCTAssertEqual(EPUBThumbnailRenderer.resolve(fraction: 0.25, weights: [1, 3]).fraction, 0)

            func scratchNames() throws -> Set<String> {
                Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                    .filter { $0.hasPrefix("BookLook-windows-") })
            }
            renderer.stop()
            let scratchBefore = try scratchNames()
            let delayed = ThumbnailReadTrace()
            let slow = EPUBThumbnailRenderer(file: file, package: package, plan: plan, rules: rules) { url, token in
                TracedThumbnailSource(base: try openEPUBSource(url, isCancelled: { token.isCancelled }),
                                      trace: delayed, stallPath: "OPS/Text/5.xhtml")
            }
            let job = Task { try await slow.render(target(5)) }
            defer { job.cancel(); slow.stop() }
            try await eventually("thumbnail staging entered its isolated source") { delayed.chapters == ["OPS/Text/5.xhtml"] }
            let staged = try scratchNames().subtracting(scratchBefore)
            XCTAssertFalse(staged.isEmpty)
            _ = try await live.evaluateJavaScript("reader.jumpSpine(5, null, null)")
            try await eventually("foreground stages and displays the same oversized chapter independently") {
                let loaded = try await live.evaluateJavaScript("""
                    reader.bounds().pending === null && Array.from(document.querySelectorAll('iframe')).some(
                      f => f.contentDocument?.querySelector('[data-pad]'))
                    """)
                return loaded as? Bool == true
            }
            XCTAssertFalse(delayed.paths.contains("cancelled"), "Foreground should finish while the worker is still blocked")
            job.cancel()
            if case .success = await job.result { XCTFail("Cancelled thumbnail survived") }
            try await eventually("cancelled thumbnail scratch is removed") { try scratchNames().isDisjoint(with: staged) }

            let timedOut = EPUBThumbnailRenderer(file: file, package: package, plan: plan, rules: rules,
                                                 timeLimit: .milliseconds(100)) { _, token in
                while !token.isCancelled { Thread.sleep(forTimeInterval: 0.005) }
                throw CancellationError()
            }
            let waitStart = ContinuousClock.now
            do {
                _ = try await timedOut.render(target(3))
                XCTFail("A stalled renderer must time out")
            } catch {
                XCTAssertEqual(String(describing: error), "timedOut")
                XCTAssertLessThan(waitStart.duration(to: .now), .seconds(1))
            }
            let finalReaderState = try await bounds(in: live)
            XCTAssertNil(finalReaderState.pending)
            XCTAssertGreaterThan(finalReaderState.scrollY, foreground.scrollY)
        }
    }

    @MainActor
    private func isFragmentVisible(in webView: WKWebView, section: Int) async throws -> Bool {
        let result = try await webView.evaluateJavaScript("""
            (() => {
              const frame = document.querySelector('iframe[title="Book section \(section + 1)"]');
              const fragment = frame?.contentDocument?.getElementById('start');
              if (!fragment) return false;
              const y = frame.getBoundingClientRect().top + fragment.getBoundingClientRect().top;
              return y >= -2 && y < innerHeight;
            })()
            """)
        return result as? Bool == true
    }

    @MainActor
    private func eventually(_ description: String, until ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if try await ready() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for \(description)")
        throw CocoaError(.coderInvalidValue)
    }

    @MainActor
    private func key(code: UInt16, function: Int, window: NSWindow) throws -> NSEvent {
        let character = String(try XCTUnwrap(UnicodeScalar(function)))
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function,
                                             timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                             characters: character, charactersIgnoringModifiers: character,
                                             isARepeat: false, keyCode: code))
    }

    private struct Bounds: Decodable {
        struct Anchor: Decodable { let index: Int }
        let width: Double
        let pages: Int
        let pending: Int?
        let total: Double
        let height: Double
        let scrollY: Double
        let anchor: Anchor
        let mounted: [Int]
    }

    @MainActor
    private func bounds(in webView: WKWebView) async throws -> Bounds {
        let result = try await webView.evaluateJavaScript("""
            (() => {
              const bounds = reader.bounds();
              return JSON.stringify({...bounds, mounted: bounds.mounted.map(entry => entry[0])});
            })()
            """)
        return try JSONDecoder().decode(Bounds.self, from: Data(try XCTUnwrap(result as? String).utf8))
    }

    @MainActor
    private func heading(in webView: WKWebView, section: Int) async throws -> String {
        let result = try await webView.evaluateJavaScript("""
            document.querySelector('iframe[title="Book section \(section + 1)"]')
              ?.contentDocument?.querySelector('h1')?.textContent.trim() ?? null
            """)
        return try XCTUnwrap(result as? String, "Section \(section) must have a rendered heading")
    }

    @MainActor
    private func descendant<T>(of view: NSView, matching match: (NSView) -> T?) -> T? {
        if let match = match(view) { return match }
        for child in view.subviews {
            if let match = descendant(of: child, matching: match) { return match }
        }
        return nil
    }

    @MainActor
    private func withReader(_ run: (EPUBPreviewController, URL) async throws -> Void) async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        _ = NSApplication.shared
        let reader = EPUBPreviewController()
        let size = reader.view.frame.size
        // Match the harness: attach to a window for layout and capture, but never order it onscreen.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = reader
        window.setContentSize(size)
        reader.view.layoutSubtreeIfNeeded()
        defer {
            reader.stop()
            window.contentViewController = nil
            window.close()
        }
        try await run(reader, workspace)
    }

    private func makeBook(in workspace: URL, title: String, sections: Int, remoteImage: URL? = nil) throws -> URL {
        let book = workspace.appendingPathComponent("\(title).epub", isDirectory: true)
        func write(_ contents: String, to path: String) throws {
            let target = book.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: target)
        }
        try write("application/epub+zip", to: "mimetype")
        try write("""
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """, to: "META-INF/container.xml")
        let manifest = (0..<sections).map { section in
            let properties = section == 0 && remoteImage != nil ? #" properties="remote-resources scripted""# : ""
            return #"<item id="s\#(section)" href="Text/\#(section).xhtml" media-type="application/xhtml+xml"\#(properties)/>"#
        }.joined(separator: "\n")
        let spine = (0..<sections).map { #"<itemref idref="s\#($0)"/>"# }.joined(separator: "\n")
        try write("""
            <package version="3.0" unique-identifier="book-id" xmlns="http://www.idpf.org/2007/opf"
                     xmlns:dc="http://purl.org/dc/elements/1.1/">
              <metadata><dc:identifier id="book-id">urn:booklook:reader-test</dc:identifier>
                <dc:title>\(title)</dc:title><dc:language>en</dc:language>
                <meta property="dcterms:modified">2020-01-01T00:00:00Z</meta></metadata>
              <manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
                <item id="style" href="Styles/main.css" media-type="text/css"/>
                <item id="mark" href="Images/mark.svg" media-type="image/svg+xml"/>
                \(remoteImage == nil ? "" : #"<item id="fixture-font" href="Fonts/fixture.ttf" media-type="font/ttf"/>"#)
                \(manifest)</manifest>
              <spine>\(spine)</spine>
            </package>
            """, to: "OPS/book.opf")
        try write("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Contents</title></head><body><nav epub:type="toc"><ol>
                <li><a href="Text/0.xhtml#start">Start</a></li>
                <li><a href="Text/\(sections - 1).xhtml#start">End</a></li>
              </ol></nav></body>
            </html>
            """, to: "OPS/nav.xhtml")
        var style = "h1 { letter-spacing: 3px; }"
        if let remoteImage {
            let font = book.appendingPathComponent("OPS/Fonts/fixture.ttf")
            try FileManager.default.createDirectory(at: font.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Use a system font at runtime rather than embedding or redistributing it.
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf"), to: font)
            style += """
                @font-face { font-family: FixtureFace; src: url('../Fonts/fixture.ttf'); }
                h1 { font-family: FixtureFace; background-image: url('\(remoteImage.absoluteString)'); }
                """
        }
        try write(style, to: "OPS/Styles/main.css")
        try write("""
            <svg xmlns="http://www.w3.org/2000/svg" width="12" height="8">
              <rect width="12" height="8" fill="blue"/>
            </svg>
            """, to: "OPS/Images/mark.svg")
        let paragraphs = String(repeating: "<p>This paragraph gives the reader measurable content.</p>\n", count: 24)
        for section in 0..<sections {
            let remoteURL = section == 0 ? remoteImage : nil
            let script = remoteURL != nil ? #"<script>document.querySelector('h1').setAttribute('data-ran', 'script');</script>"# : ""
            let handler = remoteURL != nil ? #" onclick="this.setAttribute('data-ran', 'event')""# : ""
            let remote = remoteURL.map { """
                <img id="remote" src="\($0.absoluteString)" alt="Remote image"/>
                <a id="external-link" href="\($0.absoluteString)">External</a>
                <a id="internal-link" href="\(sections - 1).xhtml#start">Internal</a>
                """ } ?? ""
            try write("""
                <html xmlns="http://www.w3.org/1999/xhtml" lang="en">
                  <head><title/><link rel="stylesheet" href="../Styles/main.css"/></head>
                  <body><a id="start"/><h1\(handler)>\(title) section \(section)</h1>
                    \(script)<img id="local" src="../Images/mark.svg" alt="Local mark"/>
                    \(remote)\(paragraphs)</body>
                </html>
                """, to: "OPS/Text/\(section).xhtml")
        }
        return book
    }
}

private final class ThumbnailReadTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var paths: [String] { lock.withLock { recorded } }
    var chapters: [String] { paths.filter { $0.hasPrefix("OPS/Text/") } }
    func append(_ path: String) { lock.withLock { recorded.append(path) } }
}

private struct TracedThumbnailSource: EPUBResourceSource {
    let base: any EPUBResourceSource
    let trace: ThumbnailReadTrace
    var stallPath: String? = nil
    func byteCount(for path: String) throws -> UInt64 { try base.byteCount(for: path) }
    func stream(_ path: String, maxBytes: Int, isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        trace.append(path)
        if path == stallPath {
            while !isCancelled() { Thread.sleep(forTimeInterval: 0.005) }
            trace.append("cancelled")
            throw CancellationError()
        }
        try base.stream(path, maxBytes: maxBytes, isCancelled: isCancelled, consume: consume)
    }
}

/// One short HTTP response per connection, bound only to an ephemeral loopback port.
private final class LoopbackImageServer: @unchecked Sendable {
    static let image = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><rect width="1" height="1"/></svg>"#.utf8)
    let queue = DispatchQueue(label: "BookLookKitTests.loopback-image")
    let listener: NWListener
    private let lock = NSLock()
    private var connections = 0
    var connectionCount: Int { lock.withLock { connections } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/svg+xml\r\nContent-Length: \(Self.image.count)\r\nConnection: close\r\n\r\n".utf8) + Self.image
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.lock.withLock { self.connections += 1 }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, error in
                guard error == nil else { connection.cancel(); return }
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
