import XCTest
@testable import BookLookKit

final class DjVuRequestTests: XCTestCase {
    func testTileWireRoundTripAndByteLimit() throws {
        let request = try XCTUnwrap(DjVuRequest(kind: .tile, page: 37, geometry: [2400, 3200, 1024, 2048, 1024, 1024]))
        let received = try XCTUnwrap(DjVuRequest(data: request.data))
        XCTAssertEqual(received.words, [2, 37, 2400, 3200, 1024, 2048, 1024, 1024])
        XCTAssertEqual(received.responseBytes, 3 * 1024 * 1024)
    }

    func testRejectsInvalidDimensionsAndTruncatedRequest() {
        XCTAssertNil(DjVuRequest(data: Data(count: 31)))
        XCTAssertNil(DjVuRequest(kind: .tile, page: 0, geometry: [10000, 10000, 0, 0, 1025, 1024]))
        XCTAssertNil(DjVuRequest(kind: .tile, page: 0, geometry: [100, 100, 99, 0, 2, 1]))
        XCTAssertNil(DjVuRequest(kind: .tile, page: 0, geometry: [Int.max, 100, 0, 0, 1, 1]))
        XCTAssertNil(DjVuRequest(kind: .pageInfo, page: -1, geometry: [0, 0, 0, 0, 0, 0]))
    }
}
