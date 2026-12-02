import AppKit
import WebKit

/// The same reader is hosted by the view-based extension and the app harness.
@MainActor
public final class EPUBPreviewController: NSViewController {
    private let status = NSTextField(wrappingLabelWithString: "")
    private let sidebar = EPUBSidebar()
    private let content = NSView()
    private var sidebarMode: EPUBSidebarModeControl { sidebar.modeControl }
    private var cancellation: EPUBCancellation?
    private var browser: EPUBReaderWebView?
    private var handler: EPUBSchemeHandler?
    var makeWindowCache: () -> EPUBWindowCache = { EPUBWindowCache() }
    private var package: EPUBPackage?
    private var renderPlan: EPUBRenderPlan?
    private var tocByPath: [String: [[String: Any]]] = [:]
    private var initialPageCount: Int?
    private var startupDeadline: Task<Void, Never>?
    private var keyMonitor: Any?
    private var viewportLoaded = false
    private var failure: EPUBPreviewFailure?
    private var zoom: Double = 1
    private var page = 1
    private var pageCount = 1
    private var scrollOffset: Double = 0
    private var lastLayout = 0
    private var nextToken = 0
    private var readyToken: Int?
    private var thumbnailJob: Task<Void, Never>?
    private var thumbnailCache: EPUBThumbnailDiskCache?
    private var thumbnailEpoch = 0
    private var dark: Bool { view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    public override func loadView() {
        let root = EPUBAppearanceView(frame: NSRect(x: 0, y: 0, width: 800, height: 560))
        root.onAppearance = { [weak self] in self?.updateAppearance() }
        view = root
        // Each host sizes this view; a preferred size adds AppKit layout constraints.

        sidebarMode.target = self
        sidebarMode.action = #selector(switchSidebarMode)
        sidebarMode.isEnabled = false
        let body = NSStackView(views: [sidebar, content])
        body.alignment = .height
        body.distribution = .fill
        body.spacing = 0
        sidebar.widthAnchor.constraint(equalToConstant: 205).isActive = true
        body.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor), body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: root.topAnchor), body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        status.alignment = .center
        status.maximumNumberOfLines = 0
        status.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: content.centerXAnchor), status.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 24),
            status.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
        ])
        sidebar.onTOC = { [weak self] target, row in self?.navigate(target, contentsRow: row) }
        sidebar.onPage = { [weak self] in self?.navigate(page: $0) }
        sidebar.onThumbnailDemand = { [weak self] in self?.scheduleThumbnail() }
    }

    /// Install a loading view synchronously; all package I/O runs off the main actor.
    /// The offscreen harness omits navigation chrome; interactive hosts keep it visible.
    public func open(_ url: URL, showsSidebar: Bool = true) {
        _ = view
        stop()
        sidebar.setThumbnailMode(showsSidebar)
        sidebarMode.selectedSegment = showsSidebar ? 1 : 0
        sidebar.isHidden = !showsSidebar
        failure = nil
        status.stringValue = "Opening \(url.lastPathComponent)…"
        status.isHidden = false
        let token = EPUBCancellation()
        cancellation = token
        thumbnailCache = EPUBThumbnailDiskCache()
        startupDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.cancellation === token else { return }
            self.showFailure("Timed out opening this EPUB. Check that the book can be opened in another reader.")
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                let package = try EPUBPackage.open(url, isCancelled: { token.isCancelled })
                let plan = try EPUBRenderPlan(package: package, isCancelled: { token.isCancelled })
                return (package, plan)
            }
            await MainActor.run { [weak self] in
                guard let self, self.cancellation === token, !token.isCancelled else { return }
                switch result {
                case .success(let (package, plan)): self.load(package, plan: plan, token: token)
                case .failure(let error): self.showFailure("Cannot open this EPUB: \(error.localizedDescription)")
                }
            }
        }
    }

    public func stop() {
        cancellation?.cancel()
        cancellation = nil
        startupDeadline?.cancel()
        startupDeadline = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        viewportLoaded = false
        thumbnailJob?.cancel()
        thumbnailJob = nil
        thumbnailEpoch += 1
        if let cache = thumbnailCache { Task(priority: .utility) { await cache.close() } }
        thumbnailCache = nil
        if let browser {
            browser.navigationDelegate = nil
            browser.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
            browser.stopLoading()
            browser.removeFromSuperview()
        }
        handler?.cancelAll()
        handler = nil
        browser = nil
        package = nil
        renderPlan = nil
        tocByPath.removeAll()
        initialPageCount = nil
        readyToken = nil
        if sidebar.hasListFocus { sidebar.window?.makeFirstResponder(nil) }
        sidebarMode.isEnabled = false
        sidebar.updatePosition(contentsRow: nil, updatingContents: true, page: 0, pageCount: 0)
        sidebar.clearThumbnails()
        lastLayout = 0
        page = 1
        pageCount = 1
        scrollOffset = 0
        zoom = 1
    }

    private func load(_ package: EPUBPackage, plan: EPUBRenderPlan, token: EPUBCancellation) {
        renderPlan = plan
        let handler = EPUBSchemeHandler(package: package, plan: plan, windows: makeWindowCache())
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: EPUBSchemeHandler.scheme)
        configuration.userContentController.add(EPUBMessageRelay(self), name: "reader")
        // WebKit content-blocker regexes do not support alternatives.
        let rules = #"["# + ["http:", "https:", "ws:", "wss:", "ftp:", "file:"].map { scheme in
            #"{"trigger":{"url-filter":"^"# + scheme + #""},"action":{"type":"block"}}"#
        }.joined(separator: ",") + "]"
        // Install the content rules before any untrusted document can load.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "BookLookOffline-v1", encodedContentRuleList: rules) { [weak self] list, error in
            Task { @MainActor [weak self] in
                guard let self, self.cancellation === token, !token.isCancelled else { return }
                guard let list else {
                    self.showFailure("Could not initialize offline EPUB rendering: \(error?.localizedDescription ?? "unknown error")")
                    return
                }
                configuration.userContentController.add(list)
                self.prepareBrowser(configuration, package: package, handler: handler)
            }
        }
    }

    private func prepareBrowser(_ configuration: WKWebViewConfiguration, package: EPUBPackage, handler: EPUBSchemeHandler) {
        self.package = package
        self.handler = handler
        let browser = EPUBReaderWebView(frame: content.bounds, configuration: configuration)
        browser.navigationDelegate = self
        browser.onCommand = { [weak self] in self?.handle($0) }
        browser.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(browser, positioned: .below, relativeTo: status)
        NSLayoutConstraint.activate([
            browser.leadingAnchor.constraint(equalTo: content.leadingAnchor), browser.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            browser.topAnchor.constraint(equalTo: content.topAnchor), browser.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        self.browser = browser
        view.layoutSubtreeIfNeeded()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak browser] event in
            guard let self, let browser, self.browser === browser,
                  let window = self.view.window, event.window === window else { return event }
            if self.sidebar.handleThumbnailArrow(event) { return nil }
            guard let responder = window.firstResponder as? NSView, responder.isDescendant(of: self.view),
                  let command = EPUBReaderWebView.command(for: event) else { return event }
            self.handle(command)
            return nil
        }
        browser.load(URLRequest(url: handler.shellURL))
    }

    private func showFailure(_ message: String) {
        stop()
        failure = EPUBPreviewFailure(message: message)
        status.stringValue = message
        status.isHidden = false
    }

    @objc private func switchSidebarMode() {
        let thumbnails = sidebarMode.selectedSegment == 1
        sidebar.setThumbnailMode(thumbnails)
        if thumbnails { sidebar.focusList() }
        scheduleThumbnail()
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.webView === browser, message.frameInfo.isMainFrame,
              message.frameInfo.request.url == handler?.shellURL,
              let data = message.body as? [String: Any], let type = data["type"] as? String else { return }
        switch type {
        case "ready": readyToken = data["token"] as? Int
        case "stage": stageWindows(data)
        case "failure": showFailure((data["reason"] as? String) ?? "An EPUB section could not be displayed.")
        case "position":
            guard renderPlan != nil,
                  let count = data["count"] as? Int, let page = data["page"] as? Int,
                  count > 0, (1...count).contains(page) else { return }
            let layout = data["layout"] as? Int ?? 0
            if lastLayout != layout || pageCount != count {
                lastLayout = layout
                thumbnailEpoch += 1
                sidebar.clearThumbnails()
            }
            self.pageCount = count
            self.page = page
            scrollOffset = data["offset"] as? Double ?? 0
            sidebar.updatePosition(contentsRow: data["tocRow"] as? Int, updatingContents: data["tocPending"] as? Bool != true,
                                   page: page, pageCount: count)
            viewportLoaded = data["loaded"] as? Bool == true
            if viewportLoaded {
                startupDeadline?.cancel()
                startupDeadline = nil
                status.isHidden = true
                sidebarMode.isEnabled = true
                scheduleThumbnail()
            }
        default: break
        }
    }

    private func stageWindows(_ data: [String: Any]) {
        guard let handler, let browser, let plan = renderPlan, let request = data["id"] as? Int else { return }
        guard let index = data["index"] as? Int else { handler.cancelStaging(); return }
        guard plan.sections.indices.contains(index), plan.sections[index].oversized else { return }
        let path = plan.sections[index].path
        let rows = tocByPath[path] ?? []
        let fragment = data["fragment"] as? String
        var fragments = Set(rows.compactMap { $0["fragment"] as? String })
        if let fragment { fragments.insert(fragment) }
        handler.stage(path, fragments: fragments) { [weak self, weak handler, weak browser] result in
            guard let self, let handler, let browser, self.handler === handler, self.browser === browser else { return }
            switch result {
            case .failure(let error):
                browser.callAsyncJavaScript("reader.stageFailed(id, reason)",
                    arguments: ["id": request, "reason": "Could not read an EPUB section: \(error.localizedDescription)"],
                    in: nil, in: .page) { _ in }
            case .success(let expansion):
                let byPart = Dictionary(grouping: rows) {
                    ($0["fragment"] as? String).flatMap { expansion.partsByFragment[$0] } ?? 0
                }
                var precedingRow: Int?
                let parts: [[String: Any]] = expansion.bodyBytes.enumerated().compactMap { part, size in
                    guard let url = handler.url(for: path, part: part) else { return nil }
                    let here = byPart[part] ?? []
                    let fallback = precedingRow
                    if let last = here.last?["row"] as? Int { precedingRow = last }
                    return ["url": url.absoluteString, "bytes": size, "toc": here,
                            "tocFallback": fallback as Any? ?? NSNull()]
                }
                let part = fragment.flatMap { expansion.partsByFragment[$0] } ?? 0
                browser.callAsyncJavaScript("reader.expand(id, parts, part)",
                    arguments: ["id": request, "parts": parts, "part": part], in: nil, in: .page) { [weak self, weak browser] result in
                    if case .failure = result, let self, self.browser === browser {
                        self.showFailure("The EPUB reader could not lay out an oversized section.")
                    }
                }
            }
        }
    }

    private func navigate(_ target: EPUBTarget, contentsRow: Int? = nil) {
        guard let index = renderPlan?.index(for: target.path) else { return }
        let args: [String: Any] = ["index": index, "fragment": target.fragment as Any? ?? NSNull(),
                                   "row": contentsRow as Any? ?? NSNull()]
        browser?.callAsyncJavaScript("reader.jumpSpine(index, fragment, row)", arguments: args, in: nil, in: .page) { _ in }
    }

    private func navigate(page: Int) {
        browser?.evaluateJavaScript("reader.page(\(page))", completionHandler: nil)
    }

    private func handle(_ command: EPUBReaderWebView.Command) {
        switch command {
        case .first: navigate(page: 1)
        case .last: navigate(page: pageCount)
        case .step(let delta): browser?.evaluateJavaScript("reader.step(\(delta))", completionHandler: nil)
        case .zoom(let factor):
            zoom = min(3, max(0.65, zoom * factor))
            updateAppearance()
        case .resetZoom:
            zoom = 1
            updateAppearance()
        }
    }

    private func updateAppearance() {
        browser?.evaluateJavaScript("reader.reflow(\(zoom), \(dark))", completionHandler: nil)
    }

    private func scheduleThumbnail() {
        guard let browser, let cache = thumbnailCache, thumbnailJob == nil,
              sidebar.thumbnailPages.prefix(20).contains(where: { !sidebar.hasThumbnail(for: $0) }) else { return }
        thumbnailJob = Task(priority: .utility) { @MainActor [weak self, weak browser] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, let browser, self.browser === browser, self.thumbnailCache === cache else { return }
            let demand = Array(self.sidebar.thumbnailPages.prefix(20))
            let requested = demand.filter { !self.sidebar.hasThumbnail(for: $0) }
            let epoch = self.thumbnailEpoch
            let page = self.page
            let loaded = self.viewportLoaded
            let startOffset = self.scrollOffset
            defer {
                if self.thumbnailCache === cache {
                    self.thumbnailJob = nil
                    if self.thumbnailEpoch != epoch || self.page != page || self.viewportLoaded != loaded
                        || self.scrollOffset != startOffset
                        || Array(self.sidebar.thumbnailPages.prefix(20)) != demand { self.scheduleThumbnail() }
                }
            }
            guard !requested.isEmpty else { return }
            let result = try? await browser.callAsyncJavaScript("return reader.thumbnailKeys(pages)",
                arguments: ["pages": requested], in: nil, contentWorld: .page)
            guard self.thumbnailCache === cache, self.thumbnailEpoch == epoch,
                  let keys = result as? [String], keys.count == requested.count else { return }
            let images = await cache.read(keys.filter { !$0.isEmpty })
            guard self.thumbnailCache === cache, self.thumbnailEpoch == epoch else { return }
            let visible = Set(self.sidebar.thumbnailPages)
            for (row, key) in zip(requested, keys) where visible.contains(row) {
                if let image = images[key] { self.sidebar.setThumbnail(NSImage(cgImage: image, size: .zero), page: row) }
            }
            // Only the reading viewport can make a new thumbnail. Disk hits
            // for other rows never mount frames or move the reading position.
            guard self.page == page, self.viewportLoaded, visible.contains(page),
                  !self.sidebar.hasThumbnail(for: page),
                  let index = requested.firstIndex(of: page) else { return }
            let offset = self.scrollOffset
            let bounds = browser.bounds
            guard !bounds.isEmpty else { return }
            // Leave headroom for a Retina backing store, even in a tall, narrow preview.
            let width = max(1, Int(min(96, 256 * bounds.width / bounds.height)))
            guard let image = try? await self.capture(browser, width: width),
                  self.thumbnailCache === cache, self.thumbnailEpoch == epoch,
                  self.page == page, self.viewportLoaded, abs(self.scrollOffset - offset) <= 2,
                  self.sidebar.thumbnailPages.contains(page) else { return }
            self.sidebar.setThumbnail(image, page: page)
            if !keys[index].isEmpty, let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                await cache.store(bitmap, for: keys[index])
            }
        }
    }

    public func snapshotPageCount() async throws -> Int {
        try await waitFor("the EPUB to open") { self.initialPageCount != nil }
        guard let initialPageCount else { throw EPUBPreviewFailure(message: "The EPUB preview was closed.") }
        return initialPageCount
    }

    public func snapshot(page: Int) async throws -> NSImage {
        let count = try await snapshotPageCount()
        guard (1...count).contains(page) else {
            throw EPUBPreviewFailure(message: "Page \(page) is outside the estimated snapshot range 1...\(count).")
        }
        guard let browser else { throw EPUBPreviewFailure(message: "The EPUB preview was closed.") }
        nextToken += 1
        let token = nextToken
        do {
            _ = try await browser.evaluateJavaScript("reader.snapshotPage(\(page), \(token))")
            try await waitFor("page \(page) to render") { self.readyToken == token }
        } catch {
            browser.evaluateJavaScript("reader.cancelSnapshot(\(token))", completionHandler: nil)
            throw error
        }
        guard self.browser === browser else { throw EPUBPreviewFailure(message: "The EPUB preview was closed.") }
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOOKLOOK_READER_TRACE"] == "1",
           let info = try? await browser.evaluateJavaScript("JSON.stringify(reader.bounds())") as? String {
            FileHandle.standardError.write(Data(("BookLook layout: " + info + "\n").utf8))
        }
        #endif
        return try await capture(browser)
    }

    private func waitFor(_ description: String, until ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while !ready() {
            if let failure { throw failure }
            guard cancellation != nil else { throw EPUBPreviewFailure(message: "The EPUB preview was closed.") }
            guard clock.now < deadline else { throw EPUBPreviewFailure(message: "Timed out waiting for \(description).") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func capture(_ browser: WKWebView, width: Int? = nil) async throws -> NSImage {
        let config = WKSnapshotConfiguration()
        config.rect = browser.bounds
        if let width { config.snapshotWidth = NSNumber(value: width) }
        config.afterScreenUpdates = true
        return try await browser.takeSnapshot(configuration: config)
    }
}

extension EPUBPreviewController: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === browser, let handler, let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        // Script-free chapters cannot run event listeners. Let WebKit report
        // link activation and translate only in-book targets to reader jumps.
        if action.navigationType == .linkActivated {
            decisionHandler(.cancel)
            if let source = action.sourceFrame.request.url, handler.isChapter(source),
               let path = handler.path(for: url), handler.isChapter(url) {
                navigate(EPUBTarget(path: path, fragment: URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment))
            }
            return
        }
        guard let target = action.targetFrame else {
            decisionHandler(.cancel)
            return
        }
        if target.isMainFrame {
            decisionHandler(url == handler.shellURL && action.navigationType == .other ? .allow : .cancel)
        } else {
            decisionHandler(action.navigationType == .other && handler.isChapter(url) ? .allow : .cancel)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === browser, let handler, webView.url == handler.shellURL, let package, let renderPlan,
              initialPageCount == nil else { return }
        tocByPath = sidebar.setTOC(package.toc)
        let sections: [[String: Any]] = renderPlan.sections.compactMap { section in
            guard let url = handler.url(for: section.path), handler.isChapter(url) else { return nil }
            return ["url": section.oversized ? NSNull() as Any : url.absoluteString,
                    "bytes": min(section.bytes, 128 << 20), "oversized": section.oversized,
                    "toc": tocByPath[section.path] ?? []]
        }
        guard sections.count == renderPlan.sections.count else { showFailure("This EPUB declares an unsupported section format."); return }
        webView.callAsyncJavaScript("return reader.start(sections, dark)", arguments: ["sections": sections, "dark": dark], in: nil, in: .page) { [weak self, weak webView] result in
            guard let self, let webView, self.browser === webView else { return }
            switch result {
            case .success(let value) where (value as? Int ?? 0) > 0: self.initialPageCount = value as? Int
            case .failure(let error): self.showFailure("The EPUB reader could not start: " + error.localizedDescription)
            default: self.showFailure("The EPUB reader did not report a valid layout.")
            }
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === browser, (error as NSError).code != NSURLErrorCancelled { showFailure("Could not start the EPUB reader: \(error.localizedDescription)") }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === browser { showFailure("Could not display this EPUB: \(error.localizedDescription)") }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === browser { showFailure("The EPUB renderer stopped unexpectedly. Try opening the file again.") }
    }
}

@MainActor private final class EPUBMessageRelay: NSObject, WKScriptMessageHandler {
    private weak var owner: EPUBPreviewController?
    init(_ owner: EPUBPreviewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

private final class EPUBAppearanceView: NSView {
    var onAppearance: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }
}

private final class EPUBReaderWebView: WKWebView {
    enum Command { case first, last, step(Int), zoom(Double), resetZoom }
    var onCommand: ((Command) -> Void)?

    static func command(for event: NSEvent) -> Command? {
        if event.modifierFlags.intersection([.command, .option, .control]) == .command {
            switch event.charactersIgnoringModifiers {
            case "+", "=": return .zoom(1.15)
            case "-", "−": return .zoom(1 / 1.15)
            case "0": return .resetZoom
            default: return nil
            }
        }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        switch event.keyCode {
        case 115: return .first
        case 119: return .last
        case 116: return .step(-1)
        case 121: return .step(1)
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        if let command = Self.command(for: event) {
            onCommand?(command)
            return
        }
        switch event.keyCode {
        case 49, 53, 123...126:
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                nextResponder?.keyDown(with: event)
                return
            }
        default: break
        }
        super.keyDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        onCommand?(.zoom(max(0.5, 1 + event.magnification)))
    }
}

private struct EPUBPreviewFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
