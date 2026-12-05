import XCTest
@testable import BookLookKit

final class DjVuPageLayoutTests: XCTestCase {
    func testWholeDocumentAndFarJumpWithoutMeasuringInterveningPages() {
        let layout = DjVuPageLayout(count: 1801)
        let width: CGFloat = 700
        XCTAssertTrue(layout.info.isEmpty)
        XCTAssertEqual(layout.page(at: 0, width: width), 0)
        XCTAssertEqual(layout.page(at: layout.top(1700, width: width), width: width), 1700)
        XCTAssertEqual(layout.page(at: layout.height(width: width), width: width), 1800)
        XCTAssertEqual(layout.count, 1801)
    }

    func testMixedSizesAndRotatedMetadataPreserveAnchorAcrossMeasurementAndResize() {
        var layout = DjVuPageLayout(count: 544)
        let width: CGFloat = 750
        let reference = layout.anchor(at: layout.top(300, width: width) + 130, width: width)
        layout.measure(0, .init(width: 800, height: 400, dpi: 100, rotation: 1))
        layout.measure(299, .init(width: 400, height: 900, dpi: 100, rotation: 0))
        layout.measure(300, .init(width: 240, height: 320, dpi: 100, rotation: 2))
        XCTAssertEqual(layout.frame(0, width: width, documentWidth: 800).height, 375)
        XCTAssertEqual(layout.frame(299, width: width, documentWidth: 800).height, 1687.5)
        for newWidth: CGFloat in [width, 388, 1320] {
            let position = layout.offset(for: reference, width: newWidth)
            let restored = layout.anchor(at: position, width: newWidth)
            XCTAssertEqual(restored.index, 300)
            XCTAssertEqual(restored.fraction, reference.fraction, accuracy: 0.000001)
        }
        XCTAssertEqual(layout.count, 544)
        XCTAssertEqual(layout.info.count, 3)
    }

    @MainActor
    func testQuickLookHintFitsTheDisplayedFirstPageAndAddsReaderChrome() throws {
        // The odd-rotation result is already landscape; raw storage was portrait.
        for (width, height, rotation, expected) in [
            (1200, 1800, 0, CGSize(width: 639, height: 778)),
            (1800, 1200, 0, CGSize(width: 879, height: 538)),
            (1800, 1200, 1, CGSize(width: 879, height: 538)),
        ] {
            let info = DjVuDecoderClient.PageInfo(width: width, height: height, dpi: 300, rotation: rotation)
            let hint = try XCTUnwrap(DjVuPreviewController.quickLookContentSize(firstPage: info))
            XCTAssertEqual(hint, expected)
            var layout = DjVuPageLayout(count: 1)
            layout.measure(0, info)
            let documentWidth = hint.width - 127
            let page = layout.frame(0, width: documentWidth - 32, documentWidth: documentWidth)
            XCTAssertEqual(page.height + 32 + 26, hint.height, accuracy: 1)
            XCTAssertEqual(page.width / page.height, CGFloat(width) / CGFloat(height), accuracy: 0.00001)
        }
    }

    @MainActor
    func testQuickLookHintRejectsInvalidDimensionsAndBoundsExtremeShapes() throws {
        for (width, height, rotation) in [(0, 5, 0), (5, -1, 0), (5, 5, 4)] {
            let info = DjVuDecoderClient.PageInfo(width: width, height: height, dpi: 300, rotation: rotation)
            XCTAssertNil(DjVuPreviewController.quickLookContentSize(firstPage: info))
        }
        let wide = DjVuDecoderClient.PageInfo(width: Int(Int32.max), height: 1, dpi: 0, rotation: 0)
        let tall = DjVuDecoderClient.PageInfo(width: 1, height: Int(Int32.max), dpi: 0, rotation: 0)
        XCTAssertEqual(DjVuPreviewController.quickLookContentSize(firstPage: wide), CGSize(width: 879, height: 298))
        XCTAssertNil(DjVuPreviewController.quickLookContentSize(firstPage: tall))
    }
}
