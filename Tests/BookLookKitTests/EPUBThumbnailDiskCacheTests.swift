import CoreGraphics
import Foundation
import XCTest
@testable import BookLookKit

final class EPUBThumbnailDiskCacheTests: XCTestCase {
    func testLazyPNGStorageLRUAndSessionCleanup() async throws {
        let temp = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let image = try makeImage()
        let first = EPUBThumbnailDiskCache(parent: temp, maxEntries: 2)
        let other = EPUBThumbnailDiskCache(parent: temp)
        let empty = await first.read(["a"])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(try contents(of: temp).isEmpty)

        await first.store(image, for: "a")
        let directory = try XCTUnwrap(contents(of: temp).first)
        XCTAssertEqual(try contents(of: directory).map { $0.pathExtension }, ["png"])
        await first.store(image, for: "b")
        let touched = await first.read(["a"])
        XCTAssertEqual(touched["a"]?.width, image.width)
        let isolated = await other.read(["a"])
        XCTAssertTrue(isolated.isEmpty)
        await first.store(image, for: "c")
        let afterEviction = await first.read(["a", "b", "c"])
        XCTAssertEqual(Set(afterEviction.keys), ["a", "c"])
        XCTAssertEqual(try contents(of: directory).count, 2)

        await first.close()
        await first.store(image, for: "late")
        let closed = await first.read(["a", "c", "late"])
        XCTAssertTrue(closed.isEmpty)
        XCTAssertTrue(try contents(of: temp).isEmpty)
    }

    func testEncodedByteLimitAndUnavailableDirectory() async throws {
        let temp = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let image = try makeImage()
        let probe = EPUBThumbnailDiskCache(parent: temp)
        await probe.store(image, for: "size")
        let directory = try XCTUnwrap(contents(of: temp).first)
        let file = try XCTUnwrap(contents(of: directory).first)
        let size = try Data(contentsOf: file).count
        await probe.close()

        let limited = EPUBThumbnailDiskCache(parent: temp, maxBytes: size)
        await limited.store(image, for: "a")
        await limited.store(image, for: "b")
        let result = await limited.read(["a", "b"])
        XCTAssertEqual(Set(result.keys), ["b"])
        let limitedDirectory = try XCTUnwrap(contents(of: temp).first)
        XCTAssertEqual(try contents(of: limitedDirectory).count, 1)
        await limited.close()

        let unavailable = EPUBThumbnailDiskCache(parent: temp.appendingPathComponent("missing"))
        await unavailable.store(image, for: "a")
        let fallback = await unavailable.read(["a"])
        XCTAssertTrue(fallback.isEmpty)
        XCTAssertTrue(try contents(of: temp).isEmpty)
    }

    private func makeTempDirectory() throws -> URL {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        return temp
    }

    private func contents(of directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    private func makeImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        return try XCTUnwrap(context.makeImage())
    }
}
