import AppKit
import XCTest
@testable import BookLookKit

final class BookPreviewTests: XCTestCase {
    @MainActor
    func testQuickLookReplacesAndDetachesReadersAcrossFormats() async throws {
        _ = NSApplication.shared
        let adapter = PreviewViewController()
        adapter.view.frame.size = NSSize(width: 640, height: 480)
        let temp = FileManager.default.temporaryDirectory
        let epub = temp.appendingPathComponent("book.epub", isDirectory: true)
        try await adapter.preparePreviewOfFile(at: epub)
        let first = try XCTUnwrap(adapter.children.first as? EPUBPreviewController)
        for suffix in ["djvu", "DJV"] {
            let scan = temp.appendingPathComponent("scan.\(suffix)")
            XCTAssertEqual(BookPreviewFormat(url: scan), .djvu)
            try await adapter.preparePreviewOfFile(at: scan)
            XCTAssertEqual(adapter.children.count, 1)
            let reader = try XCTUnwrap(adapter.children.first as? DjVuPreviewController)
            XCTAssertNil(first.parent)
            XCTAssertNil(first.view.superview)
            adapter.view.frame.size = NSSize(width: 490, height: 360)
            adapter.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(reader.view.frame.size, adapter.view.frame.size)
        }
        XCTAssertEqual(BookPreviewFormat(url: epub), .epub)
        try await adapter.preparePreviewOfFile(at: epub)
        XCTAssertTrue(adapter.children.first is EPUBPreviewController)
        adapter.viewDidDisappear()
        XCTAssertTrue(adapter.children.isEmpty)
        XCTAssertTrue(adapter.view.subviews.isEmpty)
    }
}
