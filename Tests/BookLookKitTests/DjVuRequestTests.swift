import XCTest
@testable import BookLookKit

final class DjVuRequestTests: XCTestCase {
    func testStandaloneWireRoundTripAndByteLimits() throws {
        let info = try XCTUnwrap(DjVuRequest(kind: .pageInfo, page: 37))
        XCTAssertEqual(DjVuRequest(data: info.data)?.words, [1, 37, 0, 0, 0, 0, 0, 0])
        XCTAssertTrue(info.acceptsResponse(bytes: 16))
        XCTAssertFalse(info.acceptsResponse(bytes: 15))
        let count = try XCTUnwrap(DjVuRequest(kind: .count, page: 0))
        XCTAssertTrue(count.acceptsResponse(bytes: 4))
        let text = try XCTUnwrap(DjVuRequest(kind: .text, page: 37))
        XCTAssertTrue(text.acceptsResponse(bytes: 0))
        XCTAssertTrue(text.acceptsResponse(bytes: 128 * 1024))
        XCTAssertFalse(text.acceptsResponse(bytes: 128 * 1024 + 1))
    }

    func testRejectsRemovedTileOpcodeAndInvalidStandaloneRequests() throws {
        XCTAssertNil(DjVuRequest(data: Data(count: 31)))
        XCTAssertNil(DjVuRequest(kind: .pageInfo, page: -1))
        XCTAssertNil(DjVuRequest(kind: .pageInfo, page: Int.max))
        XCTAssertNil(DjVuRequest(kind: .count, page: 1))
        var data = try XCTUnwrap(DjVuRequest(kind: .pageInfo, page: 0)).data
        data[0] = 2
        XCTAssertNil(DjVuRequest(data: data))
        data[0] = 1
        data[8] = 1
        XCTAssertNil(DjVuRequest(data: data))
    }
}
