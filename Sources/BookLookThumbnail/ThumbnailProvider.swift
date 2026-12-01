import BookLookKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        do {
            let file = try BookFile(url: request.fileURL)
            let size = request.maximumSize
            let reply = QLThumbnailReply(contextSize: size) { context in
                PlaceholderThumbnail.draw(file: file, in: context, size: size)
            }
            handler(reply, nil)
        } catch {
            handler(nil, error)
        }
    }
}
