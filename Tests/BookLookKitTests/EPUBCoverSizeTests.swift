import AppKit
import XCTest
@testable import BookLookKit

final class EPUBCoverSizeTests: XCTestCase {
    @MainActor
    func testUsableCoverRatiosAccountForSidebarAndReadingMargins() {
        for size in [CGSize(width: 520, height: 800), CGSize(width: 720, height: 720),
                     CGSize(width: 1600, height: 900), CGSize(width: 330, height: 688)] {
            let hint = EPUBPreviewController.quickLookContentSize(cover: size)
            let pane = hint.width - 205
            let artworkWidth = pane - 2 * max(18, 0.04 * pane)
            let artworkHeight = hint.height - 32
            XCTAssertEqual(artworkWidth / artworkHeight, size.width / size.height, accuracy: 0.0001)
            XCTAssertLessThanOrEqual(hint.width, 1000)
            XCTAssertLessThanOrEqual(hint.height, 720)
            XCTAssertGreaterThanOrEqual(pane, 360)
            XCTAssertGreaterThanOrEqual(hint.height, 360)
        }
    }

    @MainActor
    func testMissingInvalidAndExtremeCoverKeepsPortraitDefault() {
        for size in [nil, .zero, CGSize(width: 100, height: 1000), CGSize(width: 1000, height: 100),
                     CGSize(width: CGFloat.infinity, height: 100), CGSize(width: 100, height: CGFloat.nan),
                     CGSize(width: Double.leastNonzeroMagnitude, height: Double.greatestFiniteMagnitude)] {
            XCTAssertEqual(EPUBPreviewController.quickLookContentSize(cover: size), CGSize(width: 685, height: 720))
        }
    }
}
