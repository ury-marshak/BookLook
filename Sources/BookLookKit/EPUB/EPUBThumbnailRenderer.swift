import AppKit
import WebKit

struct EPUBThumbnailTarget: Decodable, Equatable {
    struct Part: Decodable, Equatable {
        let spine, part: Int
        let top, height: Double
    }

    let key: String
    let layout, index, width, height: Int
    let zoom: Double
    let dark: Bool
    let fraction: Double
    let end: Bool
    let parts: [Part]
}

/// Independent single-slot renderer. Never owns, navigates or measures the live reader.
@MainActor
final class EPUBThumbnailRenderer: NSObject, WKNavigationDelegate {
    private let file: URL
    private let package: EPUBPackage
    private let plan: EPUBRenderPlan
    private let rules: WKContentRuleList
    private var handler: EPUBSchemeHandler?
    private var browser: WKWebView?
    private var window: NSWindow?
    private var authorizedFrames = Set<URL>()
    private var expansion: [Int: [Int]] = [:]
    private var work: EPUBCancellation?
    private var deadline = ContinuousClock.now
    private let timeLimit: Duration
    private let openSource: @Sendable (URL, EPUBCancellation) throws -> any EPUBResourceSource

    init(file: URL, package: EPUBPackage, plan: EPUBRenderPlan, rules: WKContentRuleList,
         timeLimit: Duration = .seconds(4),
         openSource: @escaping @Sendable (URL, EPUBCancellation) throws -> any EPUBResourceSource = { url, token in
             try openEPUBSource(url, isCancelled: { token.isCancelled })
         }) {
        self.file = file
        self.package = package
        self.plan = plan
        self.rules = rules
        self.timeLimit = timeLimit
        self.openSource = openSource
    }

    func stop() {
        work?.cancel()
        handler?.cancelAll()
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        window?.contentView = nil
        window?.close()
        browser = nil
        window = nil
        handler = nil
        authorizedFrames.removeAll()
        expansion.removeAll()
    }

    func render(_ target: EPUBThumbnailTarget) async throws -> NSImage {
        guard work == nil, let start = target.parts.first,
              plan.sections.indices.contains(start.spine), start.part >= -1,
              (1...4096).contains(target.width), (1...4096).contains(target.height),
              target.width * target.height <= 4_194_304,
              (0.65...3).contains(target.zoom), (0...1).contains(target.fraction) else { throw Failure.invalidSlice }
        let token = EPUBCancellation()
        work = token
        deadline = .now + timeLimit
        var succeeded = false
        defer {
            if !succeeded { stop() }
            work = nil
        }

        let size = NSSize(width: target.width, height: target.height)
        let browser = try await surface(size: size, token: token)
        guard let handler else { throw CancellationError() }
        handler.beginThumbnail()
        _ = try await js("slice.reset(dark)", ["dark": target.dark], on: browser)
        authorizedFrames.removeAll()

        var first: Cursor
        let fraction: Double
        if target.end {
            first = try await edge(spine: plan.sections.count - 1, last: true, handler: handler)
            fraction = 0
        } else if plan.sections[start.spine].oversized, start.part == -1 {
            let weights = try await weights(for: start.spine, handler: handler)
            let resolved = Self.resolve(fraction: target.fraction, weights: weights)
            first = Cursor(spine: start.spine, part: resolved.part)
            fraction = resolved.fraction
        } else {
            first = Cursor(spine: start.spine, part: start.part)
            fraction = target.fraction
        }
        var last = first
        var mounted = 0
        let maxFrames = min(24, Int(ceil(size.height / 72)) + 4)
        func add(_ cursor: Cursor, prepend: Bool = false) async throws -> Double {
            guard mounted < maxFrames else { throw Failure.invalidSlice }
            mounted += 1
            if cursor.part >= 0 {
                _ = try await weights(for: cursor.spine, handler: handler)
            }
            let path = plan.sections[cursor.spine].path
            guard let url = handler.url(for: path, part: cursor.part >= 0 ? cursor.part : nil) else { throw Failure.invalidSlice }
            authorizedFrames.insert(url)
            let value = try await js("return await slice.add(url, zoom, dark, prepend)",
                                     ["url": url.absoluteString, "zoom": target.zoom, "dark": target.dark, "prepend": prepend], on: browser)
            guard let height = value as? Double, (72...200000).contains(height) else { throw Failure.invalidSlice }
            return height
        }
        var height = try await add(first)
        var offset = target.end ? max(0, height - size.height) : height * fraction
        if !target.end {
            while height - offset < size.height, let next = try await adjacent(last, step: 1, handler: handler) {
                height += try await add(next)
                last = next
            }
        }
        // A short tail can need a predecessor that was absent from the estimate.
        if height - offset < size.height {
            while height < size.height, let previous = try await adjacent(first, step: -1, handler: handler) {
                height += try await add(previous, prepend: true)
                first = previous
            }
            offset = max(0, height - size.height)
        }
        let dimensions = try await js("return await slice.place(offset)", ["offset": offset], on: browser) as? [Int]
        guard dimensions == [target.width, target.height], !handler.thumbnailExhausted else { throw Failure.invalidSlice }
        let config = WKSnapshotConfiguration()
        config.rect = browser.bounds
        config.snapshotWidth = NSNumber(value: max(1, Int(min(96, 192 * size.width / size.height))))
        config.afterScreenUpdates = true
        let image: NSImage = try await response { complete in
            browser.takeSnapshot(with: config) { image, error in complete(image, error) }
        }
        guard !handler.thumbnailExhausted else { throw Failure.invalidSlice }
        _ = try await js("slice.reset(dark)", ["dark": target.dark], on: browser)
        authorizedFrames.removeAll()
        handler.finishThumbnail()
        expansion.removeAll()
        succeeded = true
        return image
    }

    static func resolve(fraction: Double, weights: [Int]) -> (part: Int, fraction: Double) {
        let total = weights.reduce(0) { $0 + max(1, $1) }
        let target = fraction * Double(total)
        var start = 0.0
        for (index, bytes) in weights.enumerated() {
            let size = Double(max(1, bytes))
            if target < start + size || index == weights.count - 1 {
                return (index, min(1, max(0, (target - start) / size)))
            }
            start += size
        }
        return (0, 0)
    }

    private struct Cursor { let spine, part: Int }

    private func edge(spine: Int, last: Bool, handler: EPUBSchemeHandler) async throws -> Cursor {
        guard plan.sections[spine].oversized else { return Cursor(spine: spine, part: -1) }
        let weights = try await weights(for: spine, handler: handler)
        return Cursor(spine: spine, part: last ? weights.count - 1 : 0)
    }

    private func adjacent(_ cursor: Cursor, step: Int, handler: EPUBSchemeHandler) async throws -> Cursor? {
        if cursor.part >= 0 {
            let parts = try await weights(for: cursor.spine, handler: handler)
            let next = cursor.part + step
            if parts.indices.contains(next) { return Cursor(spine: cursor.spine, part: next) }
        }
        let spine = cursor.spine + step
        guard plan.sections.indices.contains(spine) else { return nil }
        return try await edge(spine: spine, last: step < 0, handler: handler)
    }

    private func weights(for spine: Int, handler: EPUBSchemeHandler) async throws -> [Int] {
        if let parts = expansion[spine] { return parts }
        // Reset the surface if a job would accumulate unbounded staged groups.
        guard expansion.count < 4 else { throw Failure.invalidSlice }
        let value: EPUBSchemeHandler.Expansion = try await response { complete in
            handler.stage(plan.sections[spine].path, fragments: []) { result in
                switch result {
                case .success(let value): complete(value, nil)
                case .failure(let error): complete(nil, error)
                }
            }
        }
        guard !value.bodyBytes.isEmpty else { throw Failure.invalidSlice }
        expansion[spine] = value.bodyBytes
        return value.bodyBytes
    }

    private func surface(size: NSSize, token: EPUBCancellation) async throws -> WKWebView {
        if let browser, let window {
            if window.contentView?.frame.size != size { window.setContentSize(size) }
            return browser
        }
        let file = self.file, openSource = self.openSource
        let source = Task.detached(priority: .utility) { try openSource(file, token) }
        let resources: any EPUBResourceSource = try await response { complete in
            Task {
                switch await source.result {
                case .success(let source): complete(source, nil)
                case .failure(let error): complete(nil, error)
                }
            }
        }
        let windows = EPUBWindowCache(retainedBytesBeforeStaging: 24 << 20, maxDiskBytes: 64 << 20,
                                      maxAnchorBytes: 1 << 20, stagingBudget: 24 << 20)
        let handler = EPUBSchemeHandler(package: package, plan: plan, windows: windows, thumbnailSource: resources)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: EPUBSchemeHandler.scheme)
        configuration.userContentController.add(rules)
        let bounds = NSRect(origin: .zero, size: size)
        let browser = WKWebView(frame: bounds, configuration: configuration)
        browser.navigationDelegate = self
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = browser
        window.setContentSize(size)
        self.handler = handler
        self.browser = browser
        self.window = window
        browser.load(URLRequest(url: handler.shellURL))
        // Loading the trusted shell and running JS are independent WebKit callbacks.
        while true {
            try checkWork()
            if (try? await js("return !!window.slice", [:], on: browser)) as? Bool == true { return browser }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func js(_ body: String, _ args: [String: Any], on browser: WKWebView) async throws -> Any? {
        let result: Any? = try await response { complete in
            browser.callAsyncJavaScript(body, arguments: args, in: nil, in: .page) { result in
                switch result {
                case .success(let value): complete(.some(value), nil)
                case .failure(let error): complete(nil, error)
                }
            }
        }
        return result
    }

    private final class Reply<T> { var result: Result<T, Error>? }

    // Bound even unresponsive WebKit callbacks without waiting for a task group
    // to drain a child blocked in WebKit. A failed operation tears down its surface.
    private func response<T>(_ dispatch: (@escaping (T?, Error?) -> Void) -> Void) async throws -> T {
        try checkWork()
        let reply = Reply<T>()
        dispatch { [weak reply] value, error in
            if let value { reply?.result = .success(value) }
            else { reply?.result = .failure(error ?? Failure.invalidSlice) }
        }
        while true {
            try checkWork()
            if let result = reply.result { return try result.get() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func checkWork() throws {
        try Task.checkCancellation()
        guard let work, !work.isCancelled else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw Failure.timedOut }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === browser, let url = action.request.url, let frame = action.targetFrame else { return .cancel }
        return (frame.isMainFrame ? url == handler?.shellURL : authorizedFrames.contains(url)) ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === browser { stop() }
    }

    private enum Failure: Error { case invalidSlice, timedOut }
}
