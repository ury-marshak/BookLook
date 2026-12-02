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
            try await eventually("the first page gets a thumbnail") { sidebar.hasThumbnail(for: 1) }
            let firstLayoutKey = try await webView.evaluateJavaScript("reader.thumbnailKeys([1])[0]") as? String
            XCTAssertFalse(try XCTUnwrap(firstLayoutKey).isEmpty)
            let start = try await bounds(in: webView)
            let distantRow = table.numberOfRows - 1
            XCTAssertGreaterThan(distantRow, 10)
            table.scrollRowToVisible(distantRow)
            let placeholder = try XCTUnwrap(table.view(atColumn: 0, row: distantRow, makeIfNecessary: true) as? NSTableCellView)
            XCTAssertEqual(placeholder.textField?.stringValue, "Page \(distantRow + 1)")
            XCTAssertNil(placeholder.imageView?.image)
            XCTAssertFalse(sidebar.hasThumbnail(for: distantRow + 1))
            let browsed = try await bounds(in: webView)
            XCTAssertEqual(browsed.scrollY, start.scrollY, accuracy: 1)
            XCTAssertEqual(browsed.mounted, start.mounted)

            table.selectRowIndexes(IndexSet(integer: table.numberOfRows - 1), byExtendingSelection: false)
            try await eventually("selected page updates the mark and gets an image") {
                let count = table.numberOfRows
                return count > 1 && table.selectedRow == count - 1 && sidebar.hasThumbnail(for: count)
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
                sidebar.hasThumbnail(for: 1)
            }
            let restored = try await bounds(in: webView)
            XCTAssertEqual(restored.scrollY, last.scrollY, accuracy: 1)
            XCTAssertEqual(restored.mounted, last.mounted)
            _ = try await webView.evaluateJavaScript("reader.reflow(1.25, false)")
            let reflowedKey = try await webView.evaluateJavaScript("reader.thumbnailKeys([1])[0]") as? String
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
            let chapter = """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Oversized</title>
                <link rel="stylesheet" href="../Styles/main.css"/></head><body><section id="wrapper">
                <h1 id="start">First heading</h1><p><a id="forward" href="#finish">Forward</a></p>
                \(String(repeating: "<p>" + String(repeating: "A kite flew over the lake. ", count: 6) + "</p>\n", count: 26_000))
                <h1 id="finish">Final heading</h1><img id="mark" src="../Images/mark.svg"/>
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
            try press(24, "=", .command)
            try await eventually("Command-Plus changes size without losing the middle section") {
                let size = try await browser.evaluateJavaScript(font) as? String
                let state = try await self.bounds(in: browser)
                return size != "16px" && state.anchor.index == 18 && state.pages != original.pages
            }
            try press(29, "0", .command)
            try await eventually("Command-Zero restores the default font size") {
                try await browser.evaluateJavaScript(font) as? String == "16px"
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

        _ = NSApplication.shared
        let adapter = PreviewViewController()
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 560))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        adapter.view.frame = host.bounds
        host.addSubview(adapter.view)
        try await adapter.preparePreviewOfFile(at: book)
        let reader = try XCTUnwrap(adapter.children.first as? EPUBPreviewController)
        defer {
            reader.stop()
            adapter.view.removeFromSuperview()
            window.close()
        }

        // Quick Look, not the extension controller, owns the viewport size.
        XCTAssertEqual(adapter.preferredContentSize, .zero)
        _ = try await reader.snapshot(page: 1)
        let webView = try XCTUnwrap(descendant(of: adapter.view, matching: { $0 as? WKWebView }))
        let sidebar = try XCTUnwrap(descendant(of: reader.view, matching: { $0 as? EPUBSidebar }))
        XCTAssertFalse(sidebar.isHidden)
        _ = try await webView.evaluateJavaScript("reader.jump(16, 0.35)")
        try await eventually("a middle section is mounted") {
            let position = try await self.bounds(in: webView)
            return position.anchor.index == 16 && position.pending == nil
        }
        let original = try await bounds(in: webView)
        XCTAssertEqual(original.width, 800 - sidebar.bounds.width, accuracy: 1)
        XCTAssertEqual(original.height, 560, accuracy: 1)

        for size in [NSSize(width: 440, height: 390), NSSize(width: 950, height: 710)] {
            host.setFrameSize(size)
            host.layoutSubtreeIfNeeded()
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
