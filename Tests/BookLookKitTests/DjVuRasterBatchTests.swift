import XCTest
@testable import BookLookKit

final class DjVuRasterBatchTests: XCTestCase {
    private typealias Batch = DjVuRasterBatch
    private let tile = DjVuRasterBatch.Rectangle(x: 0, y: 1, width: 2, height: 1)
    private func page(_ index: Int) -> Batch.Page { .init(index: index, width: 400, height: 800, tiles: [tile]) }

    func testRoundTripOrderedSingletonAndSeveralPages() throws {
        for pages in [[page(5)], [page(72), page(5), page(81)]] {
            let batch = try XCTUnwrap(Batch(pages: pages))
            XCTAssertEqual(try XCTUnwrap(Batch(data: batch.data)).pages, pages)
            XCTAssertEqual(batch.pixelBytes, pages.count * tile.byteCount)
        }
    }

    func testRejectsMalformedOrOversizedRequests() throws {
        let one = try XCTUnwrap(Batch(pages: [page(5)]))
        XCTAssertNil(Batch(pages: []))
        XCTAssertNil(Batch(pages: [page(1), page(1)]))
        XCTAssertNil(Batch(pages: (0..<5).map(page)))
        XCTAssertNil(Batch(pages: [page(-1)]))
        XCTAssertNil(Batch(pages: [page(Int.max)]))
        XCTAssertNil(Batch(data: Data(one.data.dropLast())))
        XCTAssertNil(Batch(data: Data(one.data.dropLast(4))))
        XCTAssertNil(Batch(data: one.data + Data(count: 4)))
        var unknown = one.data
        unknown[4] = 2
        XCTAssertNil(Batch(data: unknown))
        XCTAssertNil(Batch(pages: [.init(index: 0, width: 400, height: 800, tiles: [tile, tile])]))
        XCTAssertNil(Batch(pages: [.init(index: 0, width: 400, height: 800, tiles: [])]))
        XCTAssertNil(Batch(pages: [.init(index: 0, width: 400, height: 800, tiles: [.init(x: 399, y: 0, width: 2, height: 1)])]))
        let large = (0..<6).map { Batch.Rectangle(x: $0 * 1024, y: 0, width: 1024, height: 1024) }
        XCTAssertNil(Batch(pages: [.init(index: 0, width: 6144, height: 1024, tiles: large)]))
        let many = (0..<65).map { Batch.Rectangle(x: $0, y: 0, width: 1, height: 1) }
        XCTAssertNil(Batch(pages: [.init(index: 0, width: 65, height: 1, tiles: many)]))
    }

    func testIncrementalFramesAndPartialPrefix() throws {
        let batch = try XCTUnwrap(Batch(pages: [page(5), page(42), page(9)]))
        var parser = RasterFrames(batch: batch)
        var reply = RasterFrames.header(.start, page: 5)
        reply += RasterFrames.header(.tile, page: 5) + Data([100, 101, 102, 0, 0, 0])
        reply += RasterFrames.header(.terminal, page: 5, value: DjVuReplyStatus.ok.rawValue)
        let firstEnd = reply.count
        reply += RasterFrames.header(.start, page: 42) + RasterFrames.header(.tile, page: 42) + Data([1, 2])
        var starts: [Int] = []
        for count in 0...reply.count {
            XCTAssertTrue(parser.consume(Data(reply.prefix(count))) { starts.append($0); return true })
        }
        XCTAssertEqual(starts, [5, 42])
        XCTAssertEqual(parser.activePage, 42)
        XCTAssertEqual(parser.completedBytes, firstEnd)
        XCTAssertEqual(parser.outcomes.map(\.page), [5])
        let range = try XCTUnwrap(parser.outcomes.first?.tiles.first)
        XCTAssertEqual(Array(reply[range]), [100, 101, 102, 0, 0, 0])

        var supervisorReply = Data(reply.prefix(firstEnd))
        supervisorReply += RasterFrames.header(.start, page: 42)
        supervisorReply += RasterFrames.header(.terminal, page: 42, value: DjVuReplyStatus.overBudget.rawValue)
        var clientParser = RasterFrames(batch: batch)
        XCTAssertTrue(clientParser.consume(supervisorReply, supervisorReply: true))
        XCTAssertEqual(clientParser.completedBytes, supervisorReply.count)
        XCTAssertEqual(clientParser.outcomes.map(\.status), [.ok, .overBudget])
        XCTAssertEqual(clientParser.outcomes[1].tiles, [])
    }

    func testRejectsInvalidFrameSequencesAndLengths() throws {
        let batch = try XCTUnwrap(Batch(pages: [page(5), page(9)]))
        let start = RasterFrames.header(.start, page: 5)
        let record = RasterFrames.header(.tile, page: 5)
        let done = RasterFrames.header(.terminal, page: 5)
        let pixels = Data(count: tile.byteCount)
        let good = start + record + pixels + done
        let shortPixelFrame = start + record + Data(count: tile.byteCount - 1)
        let extraPixelFrame = start + record + pixels + Data([0])
        let budget = RasterFrames.header(.terminal, page: 5, value: DjVuReplyStatus.overBudget.rawValue)
        let invalid: [Data] = [RasterFrames.header(.start, page: 9), start + start, record, start + done,
                               start + RasterFrames.header(.tile, page: 5, value: 1),
                               shortPixelFrame + done + Data([0]), extraPixelFrame + done, good + start, start + budget]
        for bad in invalid {
            var parser = RasterFrames(batch: batch)
            XCTAssertFalse(parser.consume(bad))
        }
        var incomplete = RasterFrames(batch: batch)
        XCTAssertTrue(incomplete.consume(Data(good.dropLast())))
        XCTAssertEqual(incomplete.completedBytes, 0, "A truncated frame cannot count as a completed page")
        var extra = RasterFrames(batch: try XCTUnwrap(Batch(pages: [page(5)])))
        XCTAssertFalse(extra.consume(good + Data([0])))
    }

    func testTransportRejectsFramesBeforeAcknowledgement() throws {
        let batch = try XCTUnwrap(Batch(pages: [page(5)]))
        let start = RasterFrames.header(.start, page: 5)
        let failure = RasterFrames.header(.terminal, page: 5, value: DjVuReplyStatus.unreadable.rawValue)
        var bad = RasterFrames(batch: batch)
        XCTAssertFalse(bad.consume(start + failure, pageIsAcknowledged: { _ in false }))
        XCTAssertTrue(bad.outcomes.isEmpty)
        var good = RasterFrames(batch: batch)
        XCTAssertTrue(good.consume(start, pageIsAcknowledged: { _ in false }))
        XCTAssertTrue(good.consume(start + failure, pageIsAcknowledged: { $0 == 5 }))
        XCTAssertEqual(good.outcomes.map(\.status), [.unreadable])
    }
}
