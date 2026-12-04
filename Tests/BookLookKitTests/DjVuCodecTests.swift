import XCTest
@testable import BookLookKit

final class DjVuCodecTests: XCTestCase {
    func testBundledDecoderLinks() {
        XCTAssertTrue(DjVuCodec.version.contains("DjVuLibre"))
    }
}
