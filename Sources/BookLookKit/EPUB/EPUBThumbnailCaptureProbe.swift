#if DEBUG
import AppKit
import WebKit

/// Signed-harness diagnostic only. Uses the real resource scheme and chapter
/// sandbox but mounts a single marked fixture chapter, not a second reader.
@MainActor
public enum EPUBThumbnailCaptureProbe {
    public static func run(_ reader: EPUBPreviewController, file: URL, capture: Bool) async throws {
        let start = ContinuousClock.now
        reader.open(file, showsSidebar: false)
        let first = try await reader.snapshot(page: 1)
        try requireColor(first, .red)
        print("epub-probe phase=first-pixels elapsed=\(start.duration(to: .now))")
        fflush(stdout)
        let live = try require(reader.view.subviews.lazy.compactMap(findWebView).first)
        // The first-page marker is taller than the viewport plus overscan.
        // Wait for the reader to evict initially estimated neighboring frames.
        try await waitFor("initial mounts to settle") {
            (try? await live.evaluateJavaScript("reader.bounds().mounted.length === 1")) as? Bool == true
        }
        let window = try require(live.window)
        guard window.makeFirstResponder(live) else { throw Failure("Live reader could not acquire first responder.") }
        let stateScript = """
            (() => {
              const {scrollY, pages, pending, mounted} = reader.bounds();
              const s = document.querySelector('iframe').contentDocument.getSelection();
              return JSON.stringify([scrollY, pages, pending, mounted.map(entry => entry[0]),
                                      s.toString(), s.anchorOffset, s.focusOffset]);
            })()
            """
        let selection = try await live.evaluateJavaScript("""
            (() => {
              const chapter = document.querySelector('iframe').contentDocument;
              const range = chapter.createRange();
              range.selectNodeContents(chapter.querySelector('p'));
              const selection = chapter.getSelection();
              selection.removeAllRanges(); selection.addRange(range);
              return selection.toString();
            })()
            """) as? String
        let before = try await live.evaluateJavaScript(stateScript) as? String
        let responder = window.firstResponder
        guard selection == "Probe selection" else { throw Failure("Could not establish the live selection.") }
        if capture {
            try await captureSlice(file, at: live.bounds.size)
        } else {
            try await Task.sleep(for: .seconds(2))
        }
        let after = try await live.evaluateJavaScript(stateScript) as? String
        guard let before, before == after, window.firstResponder === responder else {
            throw Failure("Probe changed foreground state: \(String(describing: before)) → \(String(describing: after)); responder preserved=\(window.firstResponder === responder)")
        }
        print("PASS: \(capture ? "second surface captured the marked EPUB chapter" : "baseline captured the first reading pixels"); foreground state unchanged")
    }

    public static func sidebar(_ reader: EPUBPreviewController, file: URL, replacement: URL, mode: String) async throws {
        let start = ContinuousClock.now
        func log(_ message: String, from time: ContinuousClock.Instant) {
            print("epub-sidebar \(message) elapsed=\(time.duration(to: .now)) uptime-ns=\(DispatchTime.now().uptimeNanoseconds)")
            fflush(stdout)
        }
        let enabled = mode != "--baseline"
        reader.testThumbnailsEnabled = enabled
        var counts: [String: Int] = [:]
        var first = true
        reader.thumbnailEvent = { event, page in
            counts[event, default: 0] += 1
            if first && event == "published" {
                log("phase=first-thumbnail page=\(page)", from: start)
                first = false
            }
        }
        defer { reader.thumbnailEvent = nil }
        reader.open(file)
        let foreground = try await reader.snapshot(page: 1)
        try requireColor(foreground, .red)
        log("phase=first-reading-pixels", from: start)
        let sidebar = try require(descendant(reader.view) { $0 as? EPUBSidebar })
        let table = try require(descendant(sidebar) { $0 as? NSTableView })
        let live = try require(findWebView(reader.view))
        try await waitFor("initial mounts to settle") {
            (try? await live.evaluateJavaScript("reader.bounds().mounted.length === 1")) as? Bool == true
        }
        func fill(_ label: String, from time: ContinuousClock.Instant) async throws {
            let rows = sidebar.thumbnailPages
            guard rows.count > 1 else { throw Failure("Missing rows for \(label)") }
            if enabled {
                try await waitFor("\(label) visible thumbnails \(rows)") {
                    rows.allSatisfy { sidebar.hasThumbnail(for: $0) }
                }
            } else {
                try await Task.sleep(for: .milliseconds(400))
            }
            log("phase=\(label) rows=\(rows.map(String.init).joined(separator: ","))", from: time)
        }
        func readingState() async throws -> String {
            let value = try await live.evaluateJavaScript("""
                (() => { const b = reader.bounds(); return JSON.stringify([b.scrollY, b.pages, b.mounted]); })()
                """) as? String
            return try require(value)
        }
        try await fill("initial-visible", from: start)
        let before = try await readingState()
        let rowCount = table.numberOfRows
        guard rowCount > 100 else { throw Failure("Long-book fixture has only \(rowCount) pages.") }
        for (index, i) in [rowCount / 4, rowCount / 2, rowCount - 1, 0].enumerated() {
            let move = ContinuousClock.now
            table.scrollRowToVisible(i)
            try await fill("browse-\(index)", from: move)
        }
        let jump = ContinuousClock.now
        for i in [rowCount / 8, rowCount / 3, rowCount * 2 / 3, rowCount - 1, rowCount / 2, 0] {
            table.scrollRowToVisible(i)
            try await Task.sleep(for: .milliseconds(45))
        }
        try await fill("rapid-scroll", from: jump)
        guard try await readingState() == before else { throw Failure("Sidebar browsing changed foreground state.") }
        if mode == "--resize" {
            let resize = ContinuousClock.now
            let window = try require(reader.view.window)
            window.setContentSize(NSSize(width: 1440, height: 900))
            reader.view.layoutSubtreeIfNeeded()
            _ = try await live.evaluateJavaScript("reader.reflow(1.25, false)")
            try await waitFor("resized EPUB layout") {
                (try? await live.evaluateJavaScript("reader.bounds().width >= 1200")) as? Bool == true
            }
            try await fill("resize-zoom", from: resize)
        }
        let replace = ContinuousClock.now
        reader.open(replacement)
        let newImage = try await reader.snapshot(page: 1)
        try requireColor(newImage, .blue)
        try await fill("replacement", from: replace)
        print("PASS: sidebar mode=\(mode) \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        fflush(stdout)
    }

    private static func descendant<T>(_ view: NSView, _ match: (NSView) -> T?) -> T? {
        if let result = match(view) { return result }
        for child in view.subviews {
            if let result = descendant(child, match) { return result }
        }
        return nil
    }

    private static func captureSlice(_ file: URL, at size: NSSize) async throws {
        let (package, plan) = try await Task.detached(priority: .utility) {
            let package = try EPUBPackage.open(file, isCancelled: { false })
            return (package, try EPUBRenderPlan(package: package, isCancelled: { false }))
        }.value
        let handler = EPUBSchemeHandler(package: package, plan: plan, windows: EPUBWindowCache())
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: EPUBSchemeHandler.scheme)
        let surface = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        let gate = NavigationGate(handler: handler)
        surface.navigationDelegate = gate
        let window = NSWindow(contentRect: surface.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = surface
        defer {
            withExtendedLifetime(gate) {}
            surface.stopLoading()
            handler.cancelAll()
            window.contentView = nil
            window.close()
        }
        guard surface.window === window, !window.isVisible, !surface.isHiddenOrHasHiddenAncestor else {
            throw Failure("Second surface is not attached to the offscreen AppKit window.")
        }
        let path = try require(plan.sections.last?.path)
        let url = try require(handler.url(for: path))
        surface.load(URLRequest(url: handler.shellURL))
        try await waitFor("thumbnail shell") {
            (try? await surface.evaluateJavaScript("!!document.getElementById('book')")) as? Bool == true
        }
        let dimensions = try await surface.callAsyncJavaScript("""
            const frame = document.createElement('iframe');
            frame.setAttribute('sandbox', 'allow-same-origin');
            frame.style.height = `${innerHeight}px`;
            const book = document.getElementById('book');
            book.style.height = `${innerHeight}px`;
            frame.src = url;
            book.append(frame);
            return [innerWidth, innerHeight];
            """, arguments: ["url": url.absoluteString], in: nil, contentWorld: .page) as? [Double]
        guard dimensions == [size.width, size.height] else {
            throw Failure("The slice dimensions were \(String(describing: dimensions)); expected \(size).")
        }
        do {
            try await waitFor("marked thumbnail chapter") {
                (try? await surface.evaluateJavaScript("document.querySelector('iframe')?.contentDocument?.querySelector('p')?.textContent.trim() === 'Probe destination'")) as? Bool == true
            }
        } catch {
            let state = try? await surface.evaluateJavaScript("JSON.stringify([location.href, document.querySelector('iframe')?.outerHTML, document.querySelector('iframe')?.contentDocument?.documentElement?.outerHTML?.slice(0, 400)])")
            throw Failure("\(error.localizedDescription) Frame state: \(String(describing: state))")
        }
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = surface.bounds
        snapshot.snapshotWidth = 96
        snapshot.afterScreenUpdates = true
        let image = try await surface.takeSnapshot(configuration: snapshot)
        try requireColor(image, .blue)
        print("epub-probe phase=thumbnail-pixels layout=\(Int(size.width))x\(Int(size.height))")
        fflush(stdout)
        // Keep the two surfaces available for several independent footprint samples.
        try await Task.sleep(for: .seconds(2))
    }

    private static func findWebView(_ view: NSView) -> WKWebView? {
        if let browser = view as? WKWebView { return browser }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private enum Mark { case red, blue }

    private static func requireColor(_ image: NSImage, _ mark: Mark) throws {
        let pixels = NSBitmapImageRep(cgImage: try require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        for offset in [0.35, 0.5, 0.65] {
            let pixel = try require(pixels.colorAt(x: Int(Double(pixels.pixelsWide) * offset), y: pixels.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
            let strong = mark == .red ? pixel.redComponent : pixel.blueComponent
            let weak = mark == .red ? pixel.blueComponent : pixel.redComponent
            guard strong > 0.75, weak < 0.25, pixel.greenComponent < 0.25 else {
                throw Failure("Missing \(mark) EPUB pixels at \(offset): \(pixel)")
            }
        }
    }

    private static func waitFor(_ label: String, ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Timed out waiting for \(label).")
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure("The signed capture probe could not find its fixture content.") }
        return value
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private final class NavigationGate: NSObject, WKNavigationDelegate {
        let handler: EPUBSchemeHandler
        init(handler: EPUBSchemeHandler) { self.handler = handler }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let frame = action.targetFrame else { return .cancel }
            return (frame.isMainFrame ? url == handler.shellURL : handler.isChapter(url)) ? .allow : .cancel
        }
    }
}
#endif
