import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

final class EPUBCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// One handler per preview. It has no fallback to file:, URLSession, or any
/// other origin. Only the trusted shell and allowlisted package entries exist.
@MainActor
final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub-res"
    private let host = "book-\(UUID().uuidString.lowercased())"
    private let package: EPUBPackage
    private let plan: EPUBRenderPlan
    private let windows: EPUBWindowCache
    private let source: any EPUBResourceSource
    private let thumbnail: Bool
    private var thumbnailBudget: ThumbnailBudget?
    private var staging: EPUBCancellation?
    // Only the trusted shell gets these URLs. Book markup cannot invent a
    // request that re-stages a chapter after its scratch files were evicted.
    private var stagedRoutes: [String: (id: String, count: Int)] = [:]
    private let queue: DispatchQueue
    private var inFlight: [ObjectIdentifier: (task: any WKURLSchemeTask, cancellation: EPUBCancellation)] = [:]

    // WebKit content-blocker regexes do not support alternatives.
    static let offlineRulesJSON = #"["# + ["http:", "https:", "ws:", "wss:", "ftp:", "file:"].map { scheme in
        #"{"trigger":{"url-filter":"^"# + scheme + #""},"action":{"type":"block"}}"#
    }.joined(separator: ",") + "]"

    private var origin: String { "\(Self.scheme)://\(host)" }
    var shellURL: URL { URL(string: "\(origin)/reader")! }

    init(package: EPUBPackage, plan: EPUBRenderPlan, windows: EPUBWindowCache,
         thumbnailSource: (any EPUBResourceSource)? = nil) {
        self.package = package
        self.plan = plan
        self.windows = windows
        self.source = thumbnailSource ?? package.source
        self.thumbnail = thumbnailSource != nil
        queue = DispatchQueue(label: "local.booklook.epub.resources", qos: thumbnail ? .utility : .userInitiated)
    }

    func beginThumbnail() { thumbnailBudget = ThumbnailBudget() }
    var thumbnailExhausted: Bool { thumbnailBudget?.exhausted.isCancelled ?? false }

    func finishThumbnail() {
        cancelAll()
        thumbnailBudget = nil
        stagedRoutes.removeAll()
        let windows = self.windows
        queue.async { windows.clear() }
    }

    // Admission on the main actor; byte accounting only on the resource queue.
    private final class ThumbnailBudget: @unchecked Sendable {
        @MainActor var requestsRemaining = 96
        var bytesRemaining: UInt64 = 24 << 20
        var decodedBytesRemaining: UInt64 = 48 << 20
        let exhausted = EPUBCancellation()
    }

    func url(for path: String, part: Int? = nil) -> URL? {
        var url = URLComponents()
        url.scheme = Self.scheme
        url.host = host
        url.path = "/book/" + path
        if let part {
            guard let route = stagedRoutes[path], (0..<route.count).contains(part) else { return nil }
            url.queryItems = [URLQueryItem(name: "booklook-part", value: String(part)),
                              URLQueryItem(name: "booklook-key", value: route.id)]
        }
        return url.url
    }

    func path(for url: URL) -> String? {
        guard url.scheme == Self.scheme, url.host == host, url.port == nil,
              url.user == nil, url.password == nil,
              let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              encoded.hasPrefix("/book/") else { return nil }
        let components = encoded.dropFirst("/book/".count).split(separator: "/", omittingEmptySubsequences: false)
        var decoded: [String] = []
        for component in components {
            guard let part = component.removingPercentEncoding, !part.isEmpty,
                  part != ".", part != "..", !part.contains("/"), !part.contains("\\"),
                  !part.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
            decoded.append(part)
        }
        return decoded.joined(separator: "/")
    }

    func isChapter(_ url: URL) -> Bool {
        guard let path = path(for: url), let resource = package.manifest[path] else { return false }
        return Self.isMarkup(resource.mediaType.lowercased()) &&
            (part(of: url, path: path).map { $0 >= 0 } ?? true)
    }

    private func part(of url: URL, path: String) -> Int? {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let item = query.first(where: { $0.name == "booklook-part" }) else { return nil }
        guard let route = stagedRoutes[path], query.count == 2,
              query.contains(URLQueryItem(name: "booklook-key", value: route.id)),
              let value = item.value.flatMap(Int.init), (0..<route.count).contains(value) else { return -1 }
        return value
    }

    struct Expansion: Sendable {
        let bodyBytes: [Int]
        let partsByFragment: [String: Int]
    }

    func stage(_ path: String, fragments: Set<String>, completion: @escaping (Result<Expansion, Error>) -> Void) {
        cancelStaging()
        let token = EPUBCancellation()
        staging = token
        let windows = self.windows, source = self.source
        queue.async { [weak self] in
            let result = Result {
                let split = try windows.chapter(path, source: source, isCancelled: { token.isCancelled }).split
                let parts = fragments.compactMap { fragment in split.anchorParts[fragment].map { (fragment, $0.part) } }
                return Expansion(bodyBytes: split.windows.map(\.bodyBytes), partsByFragment: Dictionary(uniqueKeysWithValues: parts))
            }
            DispatchQueue.main.sync { [weak self] in
                guard let self, self.staging === token, !token.isCancelled else { return }
                self.staging = nil
                if case .success(let expansion) = result {
                    self.stagedRoutes[path] = (self.stagedRoutes[path]?.id ?? UUID().uuidString, expansion.bodyBytes.count)
                }
                completion(result)
            }
        }
    }

    func cancelStaging() {
        staging?.cancel()
        staging = nil
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, task.request.httpMethod == "GET" else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        if url == shellURL {
            let html = thumbnail ? EPUBThumbnailSliceShell.html : EPUBReaderShell.html
            reply(task, url: url, data: html, type: "text/html; charset=utf-8", policy: EPUBReaderShell.policy)
            return
        }
        guard let path = path(for: url), let resource = package.manifest[path],
              let type = Self.allowedType(resource.mediaType) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let budget = thumbnailBudget
        if thumbnail {
            guard let budget, budget.requestsRemaining > 0 else {
                budget?.exhausted.cancel()
                task.didFailWithError(URLError(.dataLengthExceedsMaximum))
                return
            }
            budget.requestsRemaining -= 1
        }
        let part = part(of: url, path: path)
        let isOversized = plan.oversizedPaths.contains(path)
        guard part.map({ $0 >= 0 }) ?? !isOversized else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let key = ObjectIdentifier(task)
        let cancellation = EPUBCancellation()
        inFlight[key] = (task, cancellation)
        let source = self.source
        let windows = self.windows
        queue.async { [weak self] in
            let result = Result {
                try checkEPUBCancellation { cancellation.isCancelled }
                func charge(_ bytes: UInt64) throws {
                    guard let budget else { return }
                    guard bytes <= budget.bytesRemaining else {
                        budget.exhausted.cancel()
                        throw EPUBError.oversizedResource(path)
                    }
                    budget.bytesRemaining -= bytes
                }
                let data: Data
                if let part {
                    guard let entry = windows.cachedChapter(path) else { throw MissingWindow.evicted }
                    guard entry.split.windows.indices.contains(part) else { throw URLError(.fileDoesNotExist) }
                    let window = entry.split.windows[part]
                    if budget != nil {
                        let values = try window.file.resourceValues(forKeys: [.fileSizeKey])
                        guard let size = values.fileSize, size >= 0 else { throw EPUBError.unreadableResource(path) }
                        try charge(UInt64(size))
                    }
                    data = try Data(contentsOf: window.file)
                } else {
                    if budget != nil { try charge(source.byteCount(for: path)) }
                    data = try source.read(path, maxBytes: type.hasPrefix("image/") ? 16 << 20 : EPUBChapterWindows.inlineLimit,
                                           isCancelled: { cancellation.isCancelled })
                }
                try checkEPUBCancellation { cancellation.isCancelled }
                return try Self.prepare(data, type: type, isStagedChapter: part != nil) { width, height in
                    guard let budget else { return }
                    // Allow for wide-color backing, not just the compressed bytes.
                    let bytes = UInt64(width * height * 8)
                    guard bytes <= budget.decodedBytesRemaining else {
                        budget.exhausted.cancel()
                        throw EPUBError.oversizedResource(path)
                    }
                    budget.decodedBytesRemaining -= bytes
                }
            }
            // Deliver this result before reading another resource. This bounds
            // pending decoded payloads as well as active decompressions.
            DispatchQueue.main.sync { [weak self] in
                guard let self, let active = self.inFlight[key], active.cancellation === cancellation,
                      !cancellation.isCancelled else { return }
                self.inFlight.removeValue(forKey: key)
                let task = active.task
                switch result {
                case let .success(payload): self.reply(task, url: url, data: payload.data, type: payload.type,
                                                       policy: Self.isMarkup(type) || type == "image/svg+xml" ? EPUBChapter.policy : nil)
                case .failure(MissingWindow.evicted):
                    guard let key = self.stagedRoutes[path]?.id else {
                        task.didFailWithError(URLError(.fileDoesNotExist))
                        return
                    }
                    self.replyChapterStatus(task, url: url, status: "evicted", key: key)
                case let .failure(error):
                    if Self.isMarkup(type) {
                        self.replyChapterStatus(task, url: url, status: "unreadable", key: self.host)
                    } else {
                        task.didFailWithError(error)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        inFlight.removeValue(forKey: ObjectIdentifier(task))?.cancellation.cancel()
    }

    func cancelAll() {
        cancelStaging()
        inFlight.values.forEach { $0.cancellation.cancel() }
        inFlight.removeAll()
    }

    private enum MissingWindow: Error { case evicted }

    // Only a mounted frame in the trusted shell interprets this response. A
    // book subresource can request bytes but cannot make the cache stage work.
    private func replyChapterStatus(_ task: any WKURLSchemeTask, url: URL, status: String, key: String) {
        let html = #"<!doctype html><meta name="booklook-\#(status)" content="\#(key)"><body></body>"#
        reply(task, url: url, data: Data(html.utf8), type: "text/html; charset=utf-8", policy: EPUBChapter.policy)
    }

    private func reply(_ task: any WKURLSchemeTask, url: URL, data: Data, type: String, policy: String?) {
        var headers = ["Content-Type": type, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
        if let policy { headers["Content-Security-Policy"] = policy }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    nonisolated private static func isMarkup(_ type: String) -> Bool {
        type == "application/xhtml+xml" || type == "text/html"
    }

    nonisolated private static func allowedType(_ original: String) -> String? {
        switch original.lowercased() {
        case "application/xhtml+xml", "text/html", "text/css", "image/svg+xml",
             "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
             "font/woff", "font/woff2", "font/ttf", "font/otf", "application/font-woff",
             "application/vnd.ms-opentype", "application/x-font-ttf", "application/x-font-opentype":
            return original.lowercased()
        default: return nil
        }
    }

    nonisolated private static func prepare(_ data: Data, type: String, isStagedChapter: Bool,
                                            admitRaster: (Int, Int) throws -> Void) throws -> (data: Data, type: String) {
        if isMarkup(type) {
            let html = try EPUBChapter.html(data, isXHTML: type == "application/xhtml+xml" || isStagedChapter)
            return (html, "text/html; charset=utf-8")
        }
        if !type.hasPrefix("image/") || type == "image/svg+xml" { return (data, type) }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        // Bound the decompressed WebKit image footprint; size on disk alone is
        // not a useful bound. ImageIO can downsample without a full-size image.
        let maxDimension = 1_320
        let scale = min(1, Double(maxDimension) / Double(max(width, height)))
        try admitRaster(max(1, Int(ceil(Double(width) * scale))), max(1, Int(ceil(Double(height) * scale))))
        if max(width, height) <= maxDimension && CGImageSourceGetCount(source) == 1 { return (data, type) }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let output = NSMutableData()
        let jpeg = type == "image/jpeg"
        let outputType = jpeg ? UTType.jpeg : UTType.png
        guard let destination = CGImageDestinationCreateWithData(output, outputType.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        CGImageDestinationAddImage(destination, image, jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary : nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileReadCorruptFile) }
        return (output as Data, jpeg ? "image/jpeg" : "image/png")
    }
}
