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
}
