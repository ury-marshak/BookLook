import CoreGraphics
import XCTest
@testable import BookLookKit

final class QuickLookSizingTests: XCTestCase {
    @MainActor
    func testTallDisplayUsesSameHeightTargetAndDifferentReaderChrome() throws {
        let frame = CGRect(x: -1728, y: 0, width: 1728, height: 1117)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame.insetBy(dx: 0, dy: 26)))
        let epub = EPUBPreviewController.quickLookContentSize(cover: CGSize(width: 600, height: 900), display: display)
        let fallback = EPUBPreviewController.quickLookContentSize(cover: nil, display: display)
        let djvu = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: page(600, 900), display: display))
        for hint in [epub, fallback, djvu] {
            XCTAssertEqual(hint.height + 40, 1117 * 0.9, accuracy: 0.001)
        }
        let pane = epub.width - 205
        XCTAssertEqual((pane - max(36, 0.08 * pane)) / (epub.height - 32), 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual((fallback.width - 205) / fallback.height, 2.0 / 3, accuracy: 0.001)
        let margin = 2 * DjVuPageLayout.margin
        XCTAssertEqual((djvu.width - 127 - margin) / (djvu.height - 26 - margin), 2.0 / 3, accuracy: 0.001)
    }

    @MainActor
    func testLandscapeEPUBDoesNotRequestSpaceBeyondTheChapterWidth() throws {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        let landscape = CGSize(width: 1600, height: 900)
        let epub = EPUBPreviewController.quickLookContentSize(cover: landscape, display: display)
        XCTAssertEqual(epub.width, 989, accuracy: 0.001)
        XCTAssertEqual(epub.height, 437.72, accuracy: 0.001)
        let fallback = EPUBPreviewController.quickLookContentSize(cover: nil, display: display)
        XCTAssertEqual(fallback.height, 965.3, accuracy: 0.001)
        let djvu = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: page(1600, 900), display: display))
        XCTAssertEqual(djvu.width, 1696, accuracy: 0.001)
    }

    @MainActor
    func testUsableBoundsAndWidthFirstOnSmallDisplay() throws {
        let frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let visible = CGRect(x: 60, y: 0, width: 964, height: 690)
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: visible))
        let portrait = EPUBPreviewController.quickLookContentSize(cover: nil, display: display)
        XCTAssertEqual(portrait.height, 618)
        let wide = EPUBPreviewController.quickLookContentSize(cover: CGSize(width: 1600, height: 900), display: display)
        let rotated = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: page(1600, 900, rotation: 1), display: display))
        let unrotated = DjVuPreviewController.quickLookContentSize(firstPage: page(1600, 900), display: display)
        XCTAssertEqual(unrotated, rotated) // metadata dimensions are already rotated by the decoder
        for hint in [wide, rotated] {
            XCTAssertEqual(hint.width, 932, accuracy: 0.001)
            XCTAssertLessThan(hint.height, portrait.height)
        }
        let pane = wide.width - 205
        XCTAssertEqual((pane - max(36, 0.08 * pane)) / (wide.height - 32), 16.0 / 9, accuracy: 0.001)
        let margin = 2 * DjVuPageLayout.margin
        XCTAssertEqual((rotated.width - 127 - margin) / (rotated.height - 26 - margin), 16.0 / 9, accuracy: 0.001)
        let square = EPUBPreviewController.quickLookContentSize(cover: CGSize(width: 500, height: 500), display: display)
        let squarePane = square.width - 205
        XCTAssertEqual(squarePane - max(36, 0.08 * squarePane), square.height - 32, accuracy: 0.001)
    }

    @MainActor
    func testUnusableGeometryAndExtremeRatios() throws {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertNil(QuickLookDisplayGeometry(frame: .zero, visibleFrame: frame))
        XCTAssertNil(QuickLookDisplayGeometry(frame: frame, visibleFrame: .infinite))
        XCTAssertNil(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame.offsetBy(dx: 2000, dy: 0)))
        XCTAssertNil(QuickLookDisplayGeometry(frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 60)))
        let display = try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        let fallback = EPUBPreviewController.quickLookContentSize(cover: nil, display: display)
        for extreme in [CGSize(width: 1, height: 100_000), CGSize(width: 100_000, height: 1),
                        CGSize(width: CGFloat.infinity, height: 1)] {
            XCTAssertEqual(EPUBPreviewController.quickLookContentSize(cover: extreme, display: display), fallback)
        }
        XCTAssertNil(DjVuPreviewController.quickLookContentSize(firstPage: page(1, 100_000), display: display))
        let wide = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: page(100_000, 1), display: display))
        XCTAssertEqual(wide.height, 240 + 26 + 2 * DjVuPageLayout.margin)
        XCTAssertLessThanOrEqual(wide.width, frame.width - 32)
        XCTAssertEqual(EPUBPreviewController.quickLookContentSize(cover: nil), CGSize(width: 685, height: 720))
        XCTAssertEqual(DjVuPreviewController.quickLookContentSize(firstPage: page(600, 900)),
                       CGSize(width: 639, height: 778))
        XCTAssertEqual(DjVuPreviewController.quickLookContentSize(firstPage: page(18, 11)),
                       CGSize(width: 879, height: 499))
    }

    func testScreenEstimatePrefersAttachedWindowThenMainThenPrimary() throws {
        func display(height: CGFloat) throws -> QuickLookDisplayGeometry {
            let frame = CGRect(x: 0, y: 0, width: 1200, height: height)
            return try XCTUnwrap(QuickLookDisplayGeometry(frame: frame, visibleFrame: frame))
        }
        let window = try display(height: 850)
        let main = try display(height: 950)
        let primary = try display(height: 1100)
        XCTAssertEqual(QuickLookDisplayGeometry.preferred(window: window, main: main, primary: primary)?.contentLimit, window.contentLimit)
        XCTAssertEqual(QuickLookDisplayGeometry.preferred(window: nil, main: main, primary: primary)?.contentLimit, main.contentLimit)
        XCTAssertEqual(QuickLookDisplayGeometry.preferred(window: nil, main: nil, primary: primary)?.contentLimit, primary.contentLimit)
        XCTAssertNil(QuickLookDisplayGeometry.preferred(window: nil, main: nil, primary: nil))
    }

    private func page(_ width: Int, _ height: Int, rotation: Int = 0) -> DjVuDecoderClient.PageInfo {
        .init(width: width, height: height, dpi: 300, rotation: rotation)
    }
}
