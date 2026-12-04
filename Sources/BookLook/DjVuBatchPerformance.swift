#if DEBUG
import AppKit
import BookLookKit
import os

/// Drives the interactive scheduler without a visible window, screenshots on disk, or failure injection.
@MainActor
enum DjVuBatchPerformance {
    private static let log = Logger(subsystem: "local.booklook", category: "DjVuBatchPerformance")
    private static let clock = ContinuousClock()

    static func run(_ reader: DjVuPreviewController, input: URL) async throws {
        try await measure("cold", page: 1, reader: reader) {
            reader.open(input, showsSidebar: false)
        }
        guard reader.pageCount == 544 else { throw Failure("Expected the 544-page DjVu sample.") }
        try await measure("far", page: 543, reader: reader) { reader.jump(to: 543) }
        try await measure("zoom", page: 543, reader: reader) { reader.testZoom(2) }
    }

    private static func measure(_ phase: String, page: Int, reader: DjVuPreviewController,
                                action: () -> Void) async throws {
        let priorWidth = reader.renderedWidth(page) ?? 0
        guard (phase == "zoom") == (priorWidth > 0) else {
            throw Failure("Unexpected cached pixels before \(phase).")
        }
        log.notice("begin \(phase, privacy: .public)")
        let start = clock.now
        action()
        try await wait(reader, page: page, phase: phase) { (reader.renderedWidth(page) ?? 0) > priorWidth }
        let firstReady = start.duration(to: clock.now)
        try drawViewport(reader, page: page)
        let firstDraw = start.duration(to: clock.now)
        try await wait(reader, page: page, phase: phase) { reader.testVisibleTilesReady(page) }
        let fullReady = start.duration(to: clock.now)
        let viewport = try drawViewport(reader, page: page)
        let fullDraw = start.duration(to: clock.now)

        // Drain the one visible page's OCR request before the next phase, so no raster
        // is cancelled and every start/reap pair belongs to exactly one interval.
        try await wait(reader, page: page, phase: phase) { reader.testTextCount(page) != nil }
        log.notice("end \(phase, privacy: .public)")
        func milliseconds(_ duration: Duration) -> String {
            let (seconds, attoseconds) = duration.components
            return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"),
                          Double(seconds) * 1000 + Double(attoseconds) / 1e15)
        }
        print("phase=\(phase) page=\(page) viewport=\(Int(viewport.width))x\(Int(viewport.height))"
              + " backing=\(reader.view.window?.backingScaleFactor ?? 1) raster_width=\(reader.renderedWidth(page) ?? 0)"
              + " first_ready_ms=\(milliseconds(firstReady)) first_draw_ms=\(milliseconds(firstDraw))"
              + " full_ready_ms=\(milliseconds(fullReady)) full_draw_ms=\(milliseconds(fullDraw))")
    }

    private static func wait(_ reader: DjVuPreviewController, page: Int, phase: String,
                             until ready: () -> Bool) async throws {
        let deadline = clock.now + .seconds(15)
        while !ready() {
            if let error = reader.pageFailure(page) { throw Failure("\(phase): \(error)") }
            guard clock.now < deadline else { throw Failure("Timed out during \(phase), page \(page).") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @discardableResult
    private static func drawViewport(_ reader: DjVuPreviewController, page: Int) throws -> NSSize {
        // The only visible scroll view is the reading pane; the sidebar is hidden.
        func findScroll(_ view: NSView) -> NSScrollView? {
            guard !view.isHidden else { return nil }
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { findScroll($0) }.first
        }
        guard let scroll = findScroll(reader.view), let canvas = scroll.documentView else {
            throw Failure("Missing DjVu viewport.")
        }
        let rect = canvas.convert(scroll.contentView.bounds, from: scroll.contentView)
        guard reader.currentPage == page, rect.intersects(reader.testPageFrame(page)),
              page == 1 || !rect.intersects(reader.testPageFrame(page - 1)),
              page == reader.pageCount || !rect.intersects(reader.testPageFrame(page + 1)),
              let bitmap = canvas.bitmapImageRepForCachingDisplay(in: rect) else {
            throw Failure("Expected a drawable viewport intersecting only page \(page).")
        }
        canvas.cacheDisplay(in: rect, to: bitmap)
        return rect.size
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
#endif
