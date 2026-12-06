import AppKit
import XCTest
@testable import BookLookKit

#if DEBUG
final class EPUBCoverPreparationTests: XCTestCase {
    @MainActor
    func testTimeoutKeepsReadingAndIgnoresLateCover() async throws {
        let book = try makeBook()
        defer { try? FileManager.default.removeItem(at: book) }
        let reader = EPUBPreviewController()
        let adapter = PreviewViewController()
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        adapter.testDisplayCandidates = { (nil, nil, display) }
        defer { adapter.viewDidDisappear() }
        let probe = HeldCover()
        defer { probe.release() }
        reader.testInspectCover = probe.inspect
        var delivered = false
        reader.testDidDeliverCover = { delivered = true }
        adapter.makePreview = { _ in .epub(reader) }
        XCTAssertEqual(PreviewViewController.initialSizingBudget, .milliseconds(250))
        let start = ContinuousClock.now
        try await adapter.preparePreviewOfFile(at: book)
        XCTAssertTrue(probe.started.isCancelled)
        XCTAssertFalse(probe.returning.isCancelled)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        let expected = EPUBPreviewController.quickLookContentSize(cover: nil, display: display)
        XCTAssertGreaterThan(expected.height, 720)
        XCTAssertEqual(adapter.preferredContentSize, expected)
        let count = try await reader.snapshotPageCount()
        XCTAssertGreaterThan(count, 0, "Reader should open while the sizing probe is still blocked")
        XCTAssertFalse(probe.returning.isCancelled)
        probe.release()
        try await until { delivered }
        XCTAssertTrue(probe.cancelled.isCancelled)
        XCTAssertEqual(adapter.preferredContentSize, expected)
    }

    @MainActor
    func testDismissCancelAndReplacePendingCoverProbe() async throws {
        let book = try makeBook()
        let scan = book.appendingPathComponent("scan.djvu")
        defer { try? FileManager.default.removeItem(at: book) }
        try Data().write(to: scan)
        for action in ["dismiss", "cancel", "replace"] {
            let reader = EPUBPreviewController()
            let djvu = DjVuPreviewController()
            djvu.testOpenCount = 1
            djvu.testMeasurePage = { _, reply in reply(.success(.init(width: 900, height: 600, dpi: 300, rotation: 0))) }
            let adapter = PreviewViewController()
            let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
            let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
            adapter.testDisplayCandidates = { (nil, display, nil) }
            defer { adapter.viewDidDisappear() }
            let probe = HeldCover()
            defer { probe.release() }
            reader.testInspectCover = probe.inspect
            var delivered = false
            reader.testDidDeliverCover = { delivered = true }
            adapter.makePreview = { BookPreviewFormat(url: $0) == .epub ? .epub(reader) : .djvu(djvu) }
            let old = Task { try await adapter.preparePreviewOfFile(at: book) }
            try await until { probe.started.isCancelled }
            XCTAssertEqual(adapter.preferredContentSize, .zero)
            switch action {
            case "dismiss": adapter.viewDidDisappear()
            case "cancel": old.cancel()
            default: try await adapter.preparePreviewOfFile(at: scan)
            }
            if action == "cancel" {
                do {
                    try await old.value
                    XCTFail("Cancelled preparation should throw")
                } catch is CancellationError {}
            } else {
                try await old.value
            }
            XCTAssertFalse(probe.returning.isCancelled)
            probe.release()
            try await until { delivered }
            XCTAssertTrue(probe.cancelled.isCancelled)
            if action == "replace" {
                XCTAssertIdentical(adapter.children.first, djvu)
                let first = DjVuDecoderClient.PageInfo(width: 900, height: 600, dpi: 300, rotation: 0)
                XCTAssertEqual(adapter.preferredContentSize, DjVuPreviewController.quickLookContentSize(firstPage: first, display: display))
                XCTAssertGreaterThan(adapter.preferredContentSize.width, 879)
            } else {
                XCTAssertEqual(adapter.preferredContentSize, .zero)
                XCTAssertTrue(adapter.children.isEmpty)
            }
        }
    }

    private func makeBook() throws -> URL {
        let book = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub", isDirectory: true)
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 600"/>"#.utf8)
        try EPUBCoverFixture.writeDirectory(book, type: "image/svg+xml", bytes: svg)
        return book
    }

    @MainActor
    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard .now < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class HeldCover: Sendable {
    let started = EPUBCancellation()
    let returning = EPUBCancellation()
    let cancelled = EPUBCancellation()
    private let gate = DispatchSemaphore(value: 0)

    var inspect: EPUBInitialCoverSize.Inspect {
        { [self] _, _, isCancelled in
            started.cancel()
            _ = gate.wait(timeout: .now() + 5)
            if isCancelled() { cancelled.cancel() }
            returning.cancel()
            return CGSize(width: 1600, height: 900) // Deliberately return a usable but obsolete result.
        }
    }

    func release() { gate.signal() }
}
#endif
