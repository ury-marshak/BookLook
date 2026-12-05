import AppKit
import XCTest
@testable import BookLookKit

final class EPUBThumbnailDemandTests: XCTestCase {
    func testLatestRowsReplacePendingJobsAndRevokeLateCompletion() throws {
        var demand = EPUBThumbnailDemand()
        var completed = Set<Int>()
        func next(_ demand: inout EPUBThumbnailDemand) -> EPUBThumbnailDemand.Ticket? {
            demand.rows.first { !completed.contains($0) }.flatMap { demand.begin($0) }
        }
        func deliver(_ ticket: EPUBThumbnailDemand.Ticket, to demand: inout EPUBThumbnailDemand) {
            if demand.accepts(ticket) { completed.insert(ticket.page) }
            demand.finish(ticket)
        }
        demand.replace(with: Array(1...5))
        for page in 1...2 {
            let ticket = try XCTUnwrap(next(&demand))
            XCTAssertEqual(ticket.page, page)
            deliver(ticket, to: &demand)
        }
        let obsolete = try XCTUnwrap(next(&demand))
        XCTAssertEqual(obsolete.page, 3)
        XCTAssertTrue(demand.replace(with: Array(20...25)))
        XCTAssertNil(next(&demand), "One running job must drain before any replacement starts")
        deliver(obsolete, to: &demand)
        XCTAssertEqual(completed, [1, 2])
        let replacement = try XCTUnwrap(next(&demand))
        XCTAssertEqual(replacement.page, 20)
        XCTAssertFalse(demand.replace(with: Array(19...23)))
        XCTAssertTrue(demand.accepts(replacement), "A job for a still-visible row stays useful")
        deliver(replacement, to: &demand)
        XCTAssertEqual(completed, [1, 2, 20])
    }

    func testRevokedJobDoesNotReviveIfItsRowReturns() throws {
        var demand = EPUBThumbnailDemand()
        demand.replace(with: [1, 2])
        let job = try XCTUnwrap(demand.begin(2))
        XCTAssertTrue(demand.replace(with: []))
        demand.replace(with: [2])
        XCTAssertFalse(demand.accepts(job))
        XCTAssertNil(demand.begin(2))
        demand.finish(job)
        let updated = try XCTUnwrap(demand.begin(2))
        demand.finish(job)
        XCTAssertTrue(demand.accepts(updated))
    }

    @MainActor
    func testSidebarDemandTracksPartialRowsAndReportsEmptyStates() async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 205, height: 480)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sidebar = EPUBSidebar(frame: rect)
        window.contentView = sidebar
        defer { window.close() }
        var emitted: [[Int]] = []
        sidebar.onThumbnailDemand = { [weak sidebar] in if let sidebar { emitted.append(sidebar.thumbnailPages) } }
        sidebar.setThumbnailMode(true)
        sidebar.updatePosition(contentsRow: nil, updatingContents: false, page: 1, pageCount: 60)
        sidebar.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        let rect20 = table.rect(ofRow: 19)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: rect20.maxY - 6))
        scroll.reflectScrolledClipView(scroll.contentView)
        await Task.yield()
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertEqual(sidebar.thumbnailPages.first, 20, "A clipped but visible edge row creates demand")
        XCTAssertFalse(sidebar.thumbnailPages.contains(1), "The current page is selected but outside the clip")
        try await expectLast(emitted: { emitted }, including: 20)
        sidebar.setThumbnailMode(false)
        try await expectLast(emitted: { emitted }, including: nil)
        sidebar.setThumbnailMode(true)
        try await expectLast(emitted: { emitted }, including: 1)
        let count = emitted.count
        sidebar.isHidden = true
        try await expectLast(emitted: { Array(emitted.dropFirst(count)) }, including: nil)
    }

    @MainActor
    private func expectLast(emitted: () -> [[Int]], including page: Int?) async throws {
        for _ in 0..<40 {
            if let last = emitted().last, page.map({ last.contains($0) }) ?? last.isEmpty { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Missing thumbnail demand for \(String(describing: page)): \(emitted())")
    }
}
