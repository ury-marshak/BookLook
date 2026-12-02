import XCTest
@testable import BookLookKit

final class BookFileTests: XCTestCase {
    func testReadsPlaceholderFileMetadata() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Fixture.epub")
        try Data([1, 2, 3]).write(to: url)
        let file = try BookFile(url: url)
        XCTAssertEqual(file.name, "Fixture.epub")
        XCTAssertEqual(file.sizeInBytes, 3)
    }
}
