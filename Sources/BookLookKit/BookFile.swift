import Foundation

public struct BookFile: Sendable {
    public let name: String
    public let sizeInBytes: Int64

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeInBytes, countStyle: .file)
    }

    public init(url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSFilePathErrorKey: url.path])
        }
        guard values.isReadable == true else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        self.name = url.lastPathComponent
        self.sizeInBytes = Int64(fileSize)
    }
}
