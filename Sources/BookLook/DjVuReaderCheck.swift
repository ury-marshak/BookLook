#if DEBUG
import AppKit
import BookLookKit

@MainActor
enum DjVuReaderCheck {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func geometry(_ reader: DjVuPreviewController) async throws {
        try await wait { reader.pageCount > 0 }
        guard reader.pageCount == 544, reader.currentPage == 1 else {
            throw Failure(errorDescription: "Expected the 544-page geometry fixture at its first page.")
        }
        try await wait { reader.measuredPage(1) != nil }
        reader.jump(to: 543)
        try await wait { reader.measuredPage(543) != nil }
        guard reader.currentPage == 543, reader.measuredPageCount < 10 else {
            throw Failure(errorDescription: "Far-page jump shifted the anchor or measured intervening pages.")
        }
        reader.jump(to: 544)
        try await wait { reader.measuredPage(544) != nil }
        guard let rotated = reader.measuredPage(544), rotated.rotation == 1 || rotated.rotation == 3,
              reader.currentPage == 544 else {
            throw Failure(errorDescription: "The last page did not retain its rotated orientation and page position.")
        }
        guard let window = reader.view.window else { throw Failure(errorDescription: "Reader has no layout window.") }
        window.setContentSize(NSSize(width: 410, height: 460))
        window.contentView?.layoutSubtreeIfNeeded()
        guard reader.pageCount == 544, reader.currentPage == 544 else {
            throw Failure(errorDescription: "Resizing changed the last-page anchor.")
        }
        reader.jump(to: 1)
        guard reader.currentPage == 1 else { throw Failure(errorDescription: "Couldn't return to the first page.") }
        print("PASS: 544 pages, far jump, rotated final page, resize anchor, and return to start")
    }

    static func tiles(_ reader: DjVuPreviewController, output: URL) async throws {
        reader.injectPageFailure(1, budget: true)
        reader.injectPageFailure(3, budget: false)
        try await wait { reader.pageFailure(1) != nil }
        guard reader.currentPage == 1, reader.pageCount == 3,
              reader.pageFailure(1)?.hasPrefix("Page too big") == true else {
            throw Failure(errorDescription: "Budget error did not stay in page 1.")
        }
        try capture(reader.view, to: output.appendingPathComponent("over-budget.png"))
        reader.jump(to: 2)
        try await wait { reader.renderedWidth(2) != nil }
        let initial = reader.renderedWidth(2) ?? 0
        guard reader.currentPage == 2 else { throw Failure(errorDescription: "Could not recover on page 2.") }
        try await wait { reader.testVisibleTilesReady(2) }
        try capture(reader.view, to: output.appendingPathComponent("rotated.png"))
        reader.testZoom(2)
        try await wait { (reader.renderedWidth(2) ?? 0) > initial && reader.testVisibleTilesReady(2) }
        guard reader.currentPage == 2, reader.retainedTileBytes <= 16 * 1024 * 1024 else {
            throw Failure(errorDescription: "Zoom lost its page anchor or exceeded its cache budget.")
        }
        try capture(reader.view, to: output.appendingPathComponent("zoomed.png"))
        try key(29, "0", [.command], reader)
        try key(119, "", [], reader)
        try await wait { reader.pageFailure(3) != nil }
        guard reader.currentPage == 3, reader.pageFailure(3) == "Couldn't render this page." else {
            throw Failure(errorDescription: "Unexplained worker stop was not a generic page error.")
        }
        try key(115, "", [], reader)
        guard reader.currentPage == 1, reader.renderedWidth(1) == nil,
              reader.pageFailure(1)?.hasPrefix("Page too big") == true else {
            throw Failure(errorDescription: "Revisiting the failed page lost its error or retried it.")
        }
        print("PASS: numbered error, same-reader recovery, rotated render, settled zoom, bounded tiles, Home/End")
    }

    static func sidebar(_ reader: DjVuPreviewController, output: URL) async throws {
        try await wait { reader.pageCount == 544 && reader.testSidebarHasImage(1) }
        reader.testSidebarBrowse(520)
        guard reader.currentPage == 1, reader.testSidebarSelection == 1, !reader.testSidebarHasImage(520) else {
            throw Failure(errorDescription: "Browsing the thumbnails moved the reading pane.")
        }
        reader.testSidebarClick(520)
        guard reader.currentPage == 520, reader.testSidebarSelection == 520 else {
            throw Failure(errorDescription: "A numbered row did not jump before its image arrived.")
        }
        try await wait { reader.testSidebarHasImage(520) && reader.testVisibleTilesReady(520) }
        try capture(reader.view, to: output.appendingPathComponent("sidebar.png"))
        reader.testToggleSidebar()
        guard reader.currentPage == 520 else { throw Failure(errorDescription: "Collapsing the sidebar moved the reader.") }
        reader.testToggleSidebar()
        guard reader.currentPage == 520 else { throw Failure(errorDescription: "Expanding the sidebar moved the reader.") }
        reader.jump(to: 42)
        guard reader.currentPage == 42, reader.testSidebarSelection == 42 else {
            throw Failure(errorDescription: "The sidebar did not track the reading position.")
        }
        print("PASS: browse without jumping, click without an image, lazy rendering, follow, and collapse anchor")
    }

    static func text(_ reader: DjVuPreviewController, output: URL) async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for page in 1...2 {
            if page == 2 {
                reader.view.window?.setContentSize(NSSize(width: 300, height: 620))
                reader.view.window?.contentView?.layoutSubtreeIfNeeded()
            }
            try await wait { reader.pageCount == 3 }
            reader.jump(to: page)
            try await wait { reader.testTextCount(page) != nil }
            guard reader.testTextCount(page) == 3 else { throw Failure(errorDescription: "Expected three text runs on page \(page).") }
            for zoom in [1.0, 2.0] {
                reader.testZoom(zoom)
                try await wait { reader.testVisibleTilesReady(page) }
                let frame = reader.testPageFrame(page)
                let boxes: [[CGFloat]] = page == 1 ? [[20, 30, 40, 20], [90, 30, 55, 20], [35, 75, 50, 20]]
                    : [[30, 180, 20, 40], [30, 95, 20, 55], [75, 155, 20, 50]]
                let width: CGFloat = page == 1 ? 240 : 120
                let height: CGFloat = page == 1 ? 120 : 240
                for (index, b) in boxes.enumerated() {
                    let expected = CGRect(x: frame.minX + b[0] / width * frame.width,
                                          y: frame.minY + b[1] / height * frame.height,
                                          width: b[2] / width * frame.width, height: b[3] / height * frame.height)
                    guard let actual = reader.testTextFrame(page, index: index),
                          abs(expected.minX - actual.minX) < 0.5, abs(expected.maxX - actual.maxX) < 0.5,
                          abs(expected.minY - actual.minY) < 0.5, abs(expected.maxY - actual.maxY) < 0.5 else {
                        throw Failure(errorDescription: "Text box did not match known scan coordinates.")
                    }
                    reader.testTextSelect(CGPoint(x: expected.midX, y: expected.midY), extending: index > 0)
                }
                guard reader.testTextCopy(pasteboard), pasteboard.string(forType: .string) == "café 漢字\nΩmega" else {
                    throw Failure(errorDescription: "Copy did not preserve Unicode and reading order.")
                }
                if zoom == 1 { try capture(reader.view, to: output.appendingPathComponent("text-\(page).png")) }
            }
            reader.testZoom(1)
        }
        reader.jump(to: 3)
        try await wait { reader.testTextCount(3) == 0 && reader.testVisibleTilesReady(3) }
        let frame = reader.testPageFrame(3)
        reader.testTextSelect(CGPoint(x: frame.midX, y: frame.midY), extending: false)
        guard !reader.testTextCopy(pasteboard), reader.pageFailure(3) == nil else {
            throw Failure(errorDescription: "Image-only page reported a selection or error.")
        }
        print("PASS: OCR boxes at fit and zoom, rotated scan, Unicode Copy, and image-only page")
    }

    private static func key(_ code: UInt16, _ chars: String, _ modifiers: NSEvent.ModifierFlags,
                            _ reader: DjVuPreviewController) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                           timestamp: 0, windowNumber: 0, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code),
              reader.testKey(event) else { throw Failure(errorDescription: "Unrecognized preview key.") }
    }

    private static func capture(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Failure(errorDescription: "No bitmap for reader check.")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(errorDescription: "Could not encode the reader check.")
        }
        try png.write(to: url)
    }

    static func batches(_ reader: DjVuPreviewController, input: URL, replacement: URL, highDensity: Bool) async throws {
        reader.open(input, showsSidebar: false)
        try await wait { reader.testPendingRaster?.page == 1 }
        guard let cold = reader.testPendingRaster, cold.tiles > 1, reader.renderedWidth(1) == nil else {
            throw Failure(errorDescription: "The cold batch did not start with a blank multi-tile viewport.")
        }
        try await wait { reader.testVisibleTilesReady(1) }
        guard reader.testViewportMatchesClip,
              reader.testRasterCommitCount == 1, reader.testLastRasterCommit?.tiles == cold.tiles,
              reader.testLastRasterCommit?.worker ?? 0 > 0 else {
            throw Failure(errorDescription: "The cold page was not published as one group.")
        }
        let originalWidth = reader.renderedWidth(1)
        reader.testHoldRaster(1)
        reader.testZoom(2)
        try await wait { reader.testPendingRaster?.page == 1 }
        let held = reader.testPendingRaster?.id
        reader.testScrollBy(8)
        guard reader.testPendingRaster?.id == held, reader.renderedWidth(1) == originalWidth,
              reader.testRasterCommitCount == 1 else {
            throw Failure(errorDescription: "Small pan restarted a useful batch or dropped provisional imagery.")
        }
        reader.jump(to: 543)
        try await wait { reader.testVisibleTilesReady(543) }
        guard reader.testViewportMatchesClip, reader.pageFailure(1) == nil, reader.testLastRasterCommit?.page == 543 else {
            throw Failure(errorDescription: "An obsolete held batch blocked the far jump or marked the old page failed.")
        }
        reader.testHoldRaster(2)
        reader.jump(to: 2)
        try await wait { reader.testPendingRaster?.page == 2 }
        reader.stop()
        guard reader.pageCount == 0, reader.testPendingRaster == nil, reader.retainedTileBytes == 0 else {
            throw Failure(errorDescription: "Closing during a batch did not clear the reader.")
        }
        reader.open(replacement, showsSidebar: false)
        try await wait { reader.pageCount != 544 && reader.testVisibleTilesReady(1) }
        guard reader.testViewportMatchesClip, reader.currentPage == 1,
              reader.testLastRasterCommit?.page == 1, reader.pageFailure(2) == nil else {
            throw Failure(errorDescription: "A cancelled document allowed an old commit or error into its replacement.")
        }
        print("PASS: one cold group, useful pan, provisional zoom, held batch cancellation, and replacement")
        guard highDensity else { return }
        reader.open(input, showsSidebar: false)
        try await wait { reader.testVisibleTilesReady(1) }
        guard let window = reader.view.window, window.backingScaleFactor == 2 else {
            throw Failure(errorDescription: "The high-density test requires a 2× layout window.")
        }
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        reader.testZoom(1.8)
        reader.testZoom(2.4)
        reader.testZoom(2)
        try await wait { reader.testVisibleTilesReady(1) }
        let viewport = reader.testViewportFrame
        guard reader.currentPage == 1, reader.retainedTileBytes <= 16 * 1024 * 1024,
              reader.testLastRasterCommit?.tiles ?? 0 > 1,
              reader.testViewportMatchesClip, viewport.height <= 900, viewport.width <= 1440,
              viewport.width < reader.testPageFrame(1).width else {
            throw Failure(errorDescription: "High-density viewport lost its anchor, batch commit, or backing bounds.")
        }
        reader.testScrollHorizontallyBy(32)
        guard reader.testViewportMatchesClip, reader.testViewportFrame.minX > viewport.minX else {
            throw Failure(errorDescription: "The viewport did not follow a horizontal pan at zoom.")
        }
        try await wait { reader.testVisibleTilesReady(1) }
        print("PASS: 1440×900 viewport at \(window.backingScaleFactor)× after rapid zoom; retained=\(reader.retainedTileBytes) B")
    }

    static func traversal(_ reader: DjVuPreviewController, large: URL) async throws {
        try await wait { reader.pageCount == 544 }
        var tilePeak = 0
        for (pass, pages) in [Array(1...544), Array((1...544).reversed())].enumerated() {
            for (step, page) in pages.enumerated() {
                reader.jump(to: page)
                try await wait { reader.renderedWidth(page) != nil || reader.pageFailure(page) != nil }
                let viewport = reader.testViewportFrame
                guard reader.currentPage == page, reader.renderedWidth(page) != nil,
                      viewport.intersects(reader.testPageFrame(page)),
                      reader.testViewportMatchesClip else {
                    throw Failure(errorDescription: "Traversal did not render page \(page): \(reader.pageFailure(page) ?? "no tile")")
                }
                tilePeak = max(tilePeak, reader.retainedTileBytes)
                if step.isMultiple(of: 100) || step == pages.count - 1 {
                    print("pass=\(pass + 1) visited=\(step + 1) page=\(page) tiles=\(reader.retainedTileBytes)")
                    fflush(stdout)
                }
            }
            _ = HarnessMemory.report(.snapshot)
        }
        reader.open(large)
        try await wait { reader.pageCount == 1801 }
        reader.testSidebarBrowse(1800)
        reader.testSidebarClick(1800)
        try await wait { reader.renderedWidth(1800) != nil }
        guard reader.currentPage == 1800, reader.measuredPageCount < 12 else {
            throw Failure(errorDescription: "Cold large-bundle jump measured intervening scans.")
        }
        reader.testZoom(2)
        try await wait { reader.testVisibleTilesReady(1800) }
        reader.open(large)
        reader.open(large)
        try await wait { reader.pageCount == 1801 && reader.renderedWidth(1) != nil }
        guard reader.currentPage == 1, tilePeak <= 16 * 1024 * 1024 else {
            throw Failure(errorDescription: "Opening a replacement did not reset or bound reader state.")
        }
        print("PASS: two 544-page passes, cold jump to 1800/1801, zoom, sidebar, and rapid replacement; tilePeak=\(tilePeak)")
    }

    static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(errorDescription: "Reader check timed out.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
#endif
