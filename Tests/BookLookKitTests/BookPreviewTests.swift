import AppKit
import XCTest
@testable import BookLookKit

final class BookPreviewTests: XCTestCase {
    @MainActor
    func testQuickLookReplacesAndDetachesReadersAcrossFormats() async throws {
        _ = NSApplication.shared
        let adapter = PreviewViewController()
        #if DEBUG
        adapter.testDisplayCandidates = { (nil, nil, nil) }
        #endif
        adapter.view.frame.size = NSSize(width: 640, height: 480)
        let temp = FileManager.default.temporaryDirectory
        let epub = temp.appendingPathComponent("book.epub", isDirectory: true)
        try await adapter.preparePreviewOfFile(at: epub)
        let epubPreference = adapter.preferredContentSize
        #if DEBUG
        XCTAssertEqual(epubPreference, NSSize(width: 685, height: 720))
        #endif
        let first = try XCTUnwrap(adapter.children.first as? EPUBPreviewController)
        for suffix in ["djvu", "DJV"] {
            let scan = temp.appendingPathComponent("scan.\(suffix)")
            XCTAssertEqual(BookPreviewFormat(url: scan), .djvu)
            try await adapter.preparePreviewOfFile(at: scan)
            XCTAssertEqual(adapter.preferredContentSize, .zero)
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
        XCTAssertEqual(adapter.preferredContentSize, epubPreference)
        XCTAssertTrue(adapter.children.first is EPUBPreviewController)
        adapter.viewDidDisappear()
        XCTAssertTrue(adapter.children.isEmpty)
        XCTAssertTrue(adapter.view.subviews.isEmpty)
    }

    #if DEBUG
    @MainActor
    func testDjVuFirstMeasurementSetsHintWithoutHostBoundsAndIsReusedAfterResize() async throws {
        let scan = try makeScanPlaceholder()
        defer { try? FileManager.default.removeItem(at: scan) }
        let adapter = PreviewViewController()
        let frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        var captures = 0
        let otherFrame = CGRect(x: 1024, y: 0, width: 1728, height: 1117)
        let other = try XCTUnwrap(QuickLookDisplayGeometry(frame: otherFrame, visibleFrame: otherFrame))
        adapter.testDisplayCandidates = { captures += 1; return (display, other, nil) }
        defer { adapter.viewDidDisappear() }
        let reader = DjVuPreviewController()
        let first = DjVuDecoderClient.PageInfo(width: 1800, height: 1200, dpi: 300, rotation: 1)
        let second = DjVuDecoderClient.PageInfo(width: 1200, height: 1800, dpi: 300, rotation: 0)
        reader.testOpenCount = 3
        var requests: [Int] = []
        reader.testMeasurePage = { index, reply in
            requests.append(index)
            reply(.success(index == 0 ? first : second))
        }
        adapter.makePreview = { _ in .djvu(reader) }
        try await adapter.preparePreviewOfFile(at: scan)
        let hint = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: first, display: display))
        XCTAssertGreaterThan(hint.width, 879)
        XCTAssertEqual(adapter.preferredContentSize, hint)
        XCTAssertEqual(requests, [0])
        XCTAssertEqual(reader.measuredPage(1)?.rotation, 1)
        XCTAssertEqual(reader.testRasterCommitCount, 0)

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 450))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        let root = adapter.view
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        let width = host.widthAnchor.constraint(equalToConstant: 620)
        let height = host.heightAnchor.constraint(equalToConstant: 450)
        NSLayoutConstraint.activate([width, height,
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor), root.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            root.topAnchor.constraint(equalTo: host.topAnchor), root.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        for size in [NSSize(width: 620, height: 450), NSSize(width: 550, height: 680)] {
            width.constant = size.width
            height.constant = size.height
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(reader.view.bounds.size, size)
            XCTAssertEqual(adapter.preferredContentSize, hint)
        }
        reader.jump(to: 2)
        try await waitUntil { reader.measuredPage(2) != nil }
        reader.jump(to: 2) // Use the measured boundary, not the estimate.
        XCTAssertEqual(reader.currentPage, 2)
        XCTAssertEqual(adapter.preferredContentSize, hint)
        XCTAssertEqual(requests.filter { $0 == 0 }.count, 1)
        XCTAssertEqual(captures, 1)
    }

    @MainActor
    func testDjVuHintDeadlineAndUnavailableMetadataLeaveSizingToHost() async throws {
        let scan = try makeScanPlaceholder()
        defer { try? FileManager.default.removeItem(at: scan) }
        let adapter = PreviewViewController()
        defer { adapter.viewDidDisappear() }
        let slow = DjVuPreviewController()
        slow.testOpenCount = 1
        var held: ((Result<DjVuDecoderClient.PageInfo, Error>) -> Void)?
        slow.testMeasurePage = { _, reply in held = reply }
        adapter.makePreview = { _ in .djvu(slow) }
        let start = ContinuousClock.now
        try await adapter.preparePreviewOfFile(at: scan)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertNil(slow.measuredPage(1))
        XCTAssertEqual(adapter.preferredContentSize, .zero)
        try XCTUnwrap(held)(.success(.init(width: 600, height: 900, dpi: 300, rotation: 0)))
        try await waitUntil { slow.measuredPage(1) != nil }
        XCTAssertEqual(slow.pageCount, 1)
        XCTAssertEqual(adapter.preferredContentSize, .zero)

        let unavailable = DjVuPreviewController()
        unavailable.testOpenCount = 2
        unavailable.testMeasurePage = { _, reply in reply(.failure(DjVuDecoderClient.Failure.unavailable)) }
        adapter.makePreview = { _ in .djvu(unavailable) }
        try await adapter.preparePreviewOfFile(at: scan)
        XCTAssertEqual(adapter.preferredContentSize, .zero)
        XCTAssertEqual(unavailable.pageCount, 2)
        XCTAssertNotNil(unavailable.pageFailure(1))
    }

    @MainActor
    func testPendingDjVuHintCannotAffectReplacementOrClosedPreview() async throws {
        let scan = try makeScanPlaceholder()
        defer { try? FileManager.default.removeItem(at: scan) }
        let epub = scan.deletingPathExtension().appendingPathExtension("epub")
        let adapter = PreviewViewController()
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        adapter.testDisplayCandidates = { (nil, display, nil) }
        let original = DjVuPreviewController()
        original.testOpenCount = 1
        var held: ((Result<DjVuDecoderClient.PageInfo, Error>) -> Void)?
        original.testMeasurePage = { _, reply in held = reply }
        adapter.makePreview = { BookPreviewFormat(url: $0) == .djvu ? .djvu(original) : BookPreview(url: $0) }
        let old = Task { try await adapter.preparePreviewOfFile(at: scan) }
        try await waitUntil { held != nil }
        try await adapter.preparePreviewOfFile(at: epub)
        try XCTUnwrap(held)(.success(.init(width: 900, height: 600, dpi: 300, rotation: 0)))
        try await old.value
        XCTAssertTrue(adapter.children.first is EPUBPreviewController)
        XCTAssertEqual(adapter.preferredContentSize, EPUBPreviewController.quickLookContentSize(cover: nil, display: display))
        XCTAssertGreaterThan(adapter.preferredContentSize.height, 720)
        XCTAssertNil(original.measuredPage(1))

        held = nil
        let second = Task { try await adapter.preparePreviewOfFile(at: scan) }
        try await waitUntil { held != nil }
        XCTAssertEqual(adapter.preferredContentSize, .zero)
        adapter.viewDidDisappear()
        try XCTUnwrap(held)(.success(.init(width: 900, height: 600, dpi: 300, rotation: 0)))
        try await second.value
        XCTAssertTrue(adapter.children.isEmpty)
        XCTAssertEqual(adapter.preferredContentSize, .zero)
    }

    @MainActor
    func testCancellingDjVuPreparationDetachesReaderAndDiscardsMetadata() async throws {
        let scan = try makeScanPlaceholder()
        defer { try? FileManager.default.removeItem(at: scan) }
        let adapter = PreviewViewController()
        let reader = DjVuPreviewController()
        reader.testOpenCount = 1
        var held: ((Result<DjVuDecoderClient.PageInfo, Error>) -> Void)?
        reader.testMeasurePage = { _, reply in held = reply }
        adapter.makePreview = { _ in .djvu(reader) }
        let pending = Task { try await adapter.preparePreviewOfFile(at: scan) }
        try await waitUntil { held != nil }
        pending.cancel()
        do {
            try await pending.value
            XCTFail("Cancelled preparation should throw")
        } catch is CancellationError {}
        try XCTUnwrap(held)(.success(.init(width: 900, height: 600, dpi: 300, rotation: 0)))
        XCTAssertTrue(adapter.children.isEmpty)
        XCTAssertEqual(adapter.preferredContentSize, .zero)
        XCTAssertNil(reader.measuredPage(1))
    }

    private func makeScanPlaceholder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".djvu")
        try Data().write(to: url)
        return url
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate() {
            guard .now < deadline else { throw DjVuDecoderClient.Failure.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    #endif
}
