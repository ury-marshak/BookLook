import AppKit

/// Owns a single numbered document and the native view of its current window.
@MainActor
public final class DjVuPreviewController: NSViewController {
    private let scroll = NSScrollView()
    private let document = DjVuCanvas()
    private let caption = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let content = NSStackView()
    private let footer = NSView()
    private let sidebar = DjVuSidebar(frame: .zero)
    private let sidebarToggle = NSButton()
    private var thumbnailInfo: (page: Int, info: DjVuDecoderClient.PageInfo)?
    private var textRuns: [Int: [DjVuTextRun]] = [:]
    private var selection: (page: Int, start: Int, end: Int)?
    private var layout = DjVuPageLayout(count: 0)
    private var client: DjVuDecoderClient?
    private var file: FileHandle?
    private var generation = UUID()
    private var snapshotOnly = false
    private var openError: Error?
    private enum Work: Equatable {
        case measure(Int)
        case tile(DjVuTileKey)
        case sidebarMeasure(Int)
        case text(Int)
        case thumbnail(Int, DjVuDecoderClient.Tile)
    }
    private var pending: (id: UUID, work: Work, token: UUID)?
    private var failures: [Int: String] = [:]
    private var cache = DjVuTileCache()
    private var pageWidth: CGFloat = 1
    private var laidOutSize = NSSize.zero
    private var adjusting = false
    private var zoom: CGFloat = 1
    private var settle: Task<Void, Never>?
    public var pageCount: Int { layout.count }
    public var currentPage: Int { pageCount == 0 ? 0 : currentIndex + 1 }

    public override func loadView() {
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.addArrangedSubview(content)
        stack.addArrangedSubview(footer)
        content.orientation = .horizontal
        content.alignment = .height
        content.spacing = 1
        content.addArrangedSubview(sidebar)
        content.addArrangedSubview(scroll)
        sidebar.widthAnchor.constraint(equalToConstant: 126).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sidebar.onBrowse = { [weak self] in if self?.adjusting == false { self?.requestWork() } }
        sidebar.onJump = { [weak self] row in self?.jump(to: row + 1) }
        caption.alignment = .center
        let background = NSVisualEffectView()
        background.material = .windowBackground
        background.blendingMode = .withinWindow
        background.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            background.topAnchor.constraint(equalTo: footer.topAnchor),
            background.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
        ])
        caption.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        caption.textColor = .secondaryLabelColor
        sidebarToggle.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle page thumbnails")
        sidebarToggle.isBordered = false
        sidebarToggle.target = self
        sidebarToggle.action = #selector(toggleSidebar)
        for control in [caption, sidebarToggle] {
            control.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(control)
        }
        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 26),
            caption.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            caption.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            sidebarToggle.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 8),
            sidebarToggle.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        document.paint = { [weak self] in self?.draw($0) }
        document.selectText = { [weak self] point, extending in self?.selectText(at: point, extending: extending) }
        document.selectedText = { [weak self] in self?.selectedText }
        document.handleKey = { [weak self] in self?.handleKey($0) == true }
        document.magnifier = { [weak self] delta in
            guard let self else { return }
            self.applyZoom(self.zoom * (1 + delta))
        }
        document.backingChanged = { [weak self] in self?.scrolled() }
        view = stack
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        guard !adjusting, scroll.contentSize != laidOutSize else { return }
        reflow()
    }

    public func open(_ url: URL, showsSidebar: Bool = true, snapshotOnly: Bool = false) {
        _ = view
        stop()
        footer.isHidden = !showsSidebar
        setSidebarVisible(showsSidebar)
        caption.stringValue = "Opening DjVu…"
        self.snapshotOnly = snapshotOnly
        document.status = "Opening DjVu…"
        reflow()
        do {
            let file = try FileHandle(forReadingFrom: url)
            let client = DjVuDecoderClient()
            self.file = file
            self.client = client
            let generation = self.generation
            client.pageCount(file) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    switch result {
                    case .success(let response):
                        self.document.status = nil
                        self.layout = DjVuPageLayout(count: response.count)
                        self.sidebar.reset(count: response.count)
                        self.reflow()
                    case .failure(let error): self.showDocumentError(error)
                    }
                }
            }
        } catch { showDocumentError(error) }
    }

    public func snapshotPageCount() async throws -> Int {
        let generation = self.generation
        while self.generation == generation {
            if let openError { throw openError }
            if pageCount > 0 { return pageCount }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DjVuDecoderClient.Failure.cancelled
    }

    /// Request only the specified scan, with the same descriptor client and
    /// RGB conversion as viewport tiles. No other pages or OCR are scheduled.
    public func snapshot(page: Int, canvas: NSSize) async throws -> NSImage {
        guard snapshotOnly, page > 0, page <= pageCount, let client, let file else {
            throw DjVuDecoderClient.Failure.invalidRequest
        }
        let generation = self.generation
        let info = try await withCheckedThrowingContinuation { continuation in
            client.pageInfo(file, index: page - 1) { continuation.resume(with: $0) }
        } as DjVuDecoderClient.PageInfo
        guard generation == self.generation else { throw DjVuDecoderClient.Failure.cancelled }
        let fit = min(canvas.width / CGFloat(info.width), canvas.height / CGFloat(info.height))
        let scale = min(1, fit, CGFloat(DjVuRequest.maximumTileSide) / CGFloat(max(info.width, info.height)))
        let width = max(1, Int((CGFloat(info.width) * scale).rounded(.down)))
        let height = max(1, Int((CGFloat(info.height) * scale).rounded(.down)))
        let tile = DjVuDecoderClient.Tile(pageWidth: width, pageHeight: height, x: 0, y: 0, width: width, height: height)
        let data = try await withCheckedThrowingContinuation { continuation in
            #if DEBUG
            if ProcessInfo.processInfo.environment["BOOKLOOK_TEST_DJVU_BUDGET"] == "1" {
                client.testWorker(file, index: page - 1, tile: tile, exceedsBudget: true) { continuation.resume(with: $0) }
                return
            }
            #endif
            client.render(file, index: page - 1, tile: tile) { continuation.resume(with: $0) }
        } as Data
        guard generation == self.generation else { throw DjVuDecoderClient.Failure.cancelled }
        guard let scan = djVuRGBImage(data, width: width, height: height) else { throw DjVuDecoderClient.Failure.workerStopped }
        let drawWidth = CGFloat(info.width) * fit, drawHeight = CGFloat(info.height) * fit
        let target = CGRect(x: (canvas.width - drawWidth) / 2, y: (canvas.height - drawHeight) / 2,
                            width: drawWidth, height: drawHeight)
        return NSImage(size: canvas, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            scan.draw(in: target)
            return true
        }
    }

    public func stop() {
        generation = UUID()
        client?.close()
        client = nil
        file = nil
        pending = nil
        failures = [:]
        cache = DjVuTileCache()
        settle?.cancel()
        settle = nil
        zoom = 1
        #if DEBUG
        injectedPageFailure.removeAll()
        #endif
        layout = DjVuPageLayout(count: 0)
        thumbnailInfo = nil
        textRuns = [:]
        selection = nil
        sidebar.reset(count: 0)
        guard isViewLoaded else { return }
        document.status = nil
        openError = nil
        caption.stringValue = ""
        reflow()
    }

    /// One-based document page. Unvisited pages are immediately addressable.
    public func jump(to page: Int) {
        guard page >= 1, page <= pageCount else { return }
        scrollTo(y: layout.top(page - 1, width: pageWidth))
        scrolled()
    }

    @objc private func toggleSidebar() { setSidebarVisible(sidebar.isHidden) }

    private func setSidebarVisible(_ visible: Bool) {
        let anchor = layout.anchor(at: self.visible.minY, width: pageWidth)
        adjusting = true
        sidebar.isHidden = !visible
        sidebarToggle.toolTip = visible ? "Hide page thumbnails" : "Show page thumbnails"
        view.layoutSubtreeIfNeeded()
        reflow(preserving: anchor)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard pageCount > 0 else { return false }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": applyZoom(zoom * 1.25)
            case "-", "−": applyZoom(zoom / 1.25)
            case "0": applyZoom(1)
            default: return false
            }
        } else if event.modifierFlags.intersection([.control, .option, .shift]).isEmpty {
            switch event.keyCode {
            case 115: scrollTo(y: 0) // Home
            case 119: scrollTo(y: document.bounds.height) // End
            case 116: scrollTo(y: visible.minY - max(1, visible.height - 32))
            case 121: scrollTo(y: visible.minY + max(1, visible.height - 32))
            default: return false
            }
            scrolled()
        } else { return false }
        return true
    }

    private func applyZoom(_ factor: CGFloat) {
        guard pageCount > 0, factor.isFinite else { return }
        let value = min(6, max(0.5, factor))
        guard abs(value - zoom) > 0.0001 else { return }
        settle?.cancel()
        settle = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            self?.settle = nil
            self?.scrolled()
        }
        zoom = value
        reflow()
    }

    #if DEBUG
    public func measuredPage(_ page: Int) -> DjVuDecoderClient.PageInfo? {
        guard page > 0 else { return nil }
        return layout.info[page - 1]
    }
    public var measuredPageCount: Int { layout.info.count }
    public var retainedTileBytes: Int { cache.byteCount }
    public func renderedWidth(_ page: Int) -> Int? {
        cache.tiles(for: page - 1).map { $0.0.pixelsWide }.max()
    }
    public func testVisibleTilesReady(_ page: Int) -> Bool {
        let tiles = visibleTiles(page - 1)
        return !tiles.isEmpty && tiles.allSatisfy { cache.contains($0) }
    }
    public func testTextCount(_ page: Int) -> Int? { textRuns[page - 1]?.count }
    public func testTextFrame(_ page: Int, index: Int) -> CGRect? {
        guard let runs = textRuns[page - 1], runs.indices.contains(index), let info = layout.info[page - 1] else { return nil }
        return runs[index].frame(in: pageFrame(page - 1), info: info)
    }
    public func testPageFrame(_ page: Int) -> CGRect { pageFrame(page - 1) }
    public func testTextSelect(_ point: CGPoint, extending: Bool) { selectText(at: point, extending: extending) }
    public func testTextCopy(_ pasteboard: NSPasteboard) -> Bool { document.copySelection(to: pasteboard) }
    public var testSidebarSelection: Int { sidebar.selectedPage + 1 }
    public func testSidebarBrowse(_ page: Int) { sidebar.browse(to: page - 1) }
    public func testSidebarClick(_ page: Int) { sidebar.activate(page - 1) }
    public func testSidebarHasImage(_ page: Int) -> Bool { sidebar.hasImage(page - 1) }
    public func testToggleSidebar() { toggleSidebar() }
    public func pageFailure(_ page: Int) -> String? { failures[page - 1] }
    public func testZoom(_ scale: CGFloat) { applyZoom(scale) }
    public func testKey(_ event: NSEvent) -> Bool { handleKey(event) }
    public func injectPageFailure(_ page: Int, budget: Bool) {
        guard page > 0 else { return }
        injectedPageFailure[page - 1] = budget
    }
    private var injectedPageFailure: [Int: Bool] = [:]
    #endif

    private var viewportPageWidth: CGFloat { max(1, scroll.contentSize.width - 2 * DjVuPageLayout.margin) }
    private var visible: CGRect { scroll.contentView.bounds }
    private var currentIndex: Int {
        layout.page(at: visible.minY + 0.5, width: pageWidth)
    }

    private func showDocumentError(_ error: Error) {
        openError = error
        document.status = error.localizedDescription
        caption.stringValue = ""
        reflow()
    }

    private func reflow(preserving anchor: DjVuPageLayout.Anchor? = nil) {
        let anchor = anchor ?? layout.anchor(at: visible.minY, width: pageWidth)
        let oldFrameX = (document.bounds.width - pageWidth) / 2
        let horizontalAnchor = (visible.midX - oldFrameX) / pageWidth
        adjusting = true
        defer {
            adjusting = false
            scrolled()
        }
        laidOutSize = scroll.contentSize
        pageWidth = max(1, viewportPageWidth * zoom)
        let width = max(scroll.contentSize.width, pageWidth + 2 * DjVuPageLayout.margin)
        // Permit the last page to reach the leading edge even when it is short.
        let height = pageCount == 0 ? scroll.contentSize.height : max(layout.height(width: pageWidth),
            layout.top(pageCount - 1, width: pageWidth) + scroll.contentSize.height)
        document.setFrameSize(NSSize(width: width, height: height))
        let x = (width - pageWidth) / 2 + horizontalAnchor * pageWidth - scroll.contentSize.width / 2
        scrollTo(y: pageCount == 0 ? 0 : layout.offset(for: anchor, width: pageWidth), x: x)
        document.needsDisplay = true
    }

    private func scrollTo(y: CGFloat, x: CGFloat? = nil) {
        let clip = scroll.contentView
        var target = clip.bounds
        target.origin.y = max(0, y)
        if let x { target.origin.x = max(0, x) }
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        guard !adjusting, pageCount > 0 else { return }
        caption.stringValue = "\(currentPage) of \(pageCount)"
        sidebar.follow(currentIndex)
        requestWork()
    }

    private func pageFrame(_ page: Int) -> CGRect {
        layout.frame(page, width: pageWidth, documentWidth: document.bounds.width)
    }

    private func visibleTiles(_ page: Int) -> [DjVuTileKey] {
        guard let info = layout.info[page], failures[page] == nil else { return [] }
        return DjVuTileKey.visible(page: page, frame: pageFrame(page), viewport: visible, info: info,
                                   backingScale: view.window?.backingScaleFactor ?? 1)
    }

    private func requestWork() {
        guard !snapshotOnly else { return }
        guard let client, let file, pageCount > 0, visible.width > 1, visible.height > 1 else { return }
        let first = layout.page(at: visible.minY, width: pageWidth)
        let last = layout.page(at: visible.maxY, width: pageWidth)
        let candidates = [currentIndex] + (first...last).filter { $0 != currentIndex }
        cache.evict(outside: max(0, first - 1)...min(pageCount - 1, last + 1))
        let textPages = Set(candidates.prefix(4))
        textRuns = textRuns.filter { textPages.contains($0.key) }
        if let selection, !textPages.contains(selection.page) { self.selection = nil }
        var tasks: [Work] = []
        var targetTiles: Set<DjVuTileKey> = []
        var targetBytes = 0
        for page in candidates where failures[page] == nil {
            if layout.info[page] == nil { tasks.append(.measure(page)); continue }
            guard settle == nil else { continue }
            let frame = pageFrame(page)
            let viewport = visible
            let tiles = visibleTiles(page).sorted { lhs, rhs in
                func distance(_ key: DjVuTileKey) -> CGFloat {
                    let r = key.frame(in: frame)
                    return hypot(r.midX - viewport.midX, r.midY - viewport.midY)
                }
                return distance(lhs) < distance(rhs)
            }
            for tile in tiles where targetBytes + tile.byteCount <= DjVuTileCache.budget {
                targetTiles.insert(tile)
                targetBytes += tile.byteCount
                if !cache.contains(tile) { tasks.append(.tile(tile)) }
            }
        }
        if tasks.isEmpty, settle == nil {
            for page in candidates.prefix(4) where failures[page] == nil && textRuns[page] == nil
                && !cache.tiles(for: page).isEmpty {
                tasks.append(.text(page))
            }
        }
        if tasks.isEmpty, settle == nil {
            for page in sidebar.visiblePages where failures[page] == nil && sidebar.canRequest(page) {
                if let info = layout.info[page] ?? (thumbnailInfo?.page == page ? thumbnailInfo?.info : nil) {
                    let scale = min(1, 188 / Double(info.width), 152 / Double(info.height))
                    let width = max(1, Int(Double(info.width) * scale))
                    let height = max(1, Int(Double(info.height) * scale))
                    tasks.append(.thumbnail(page, .init(pageWidth: width, pageHeight: height,
                                                        x: 0, y: 0, width: width, height: height)))
                } else {
                    tasks.append(.sidebarMeasure(page))
                }
            }
        }
        if let pending {
            if tasks.contains(pending.work) { return }
            client.cancel(pending.id)
            self.pending = nil
        }
        guard let task = tasks.first else { return }
        let generation = self.generation
        let token = UUID()
        switch task {
        case .measure(let page):
            let id = client.pageInfo(file, index: page) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    switch result {
                    case .success(let info):
                        let anchor = self.layout.anchor(at: self.visible.minY, width: self.pageWidth)
                        self.layout.measure(page, info)
                        self.reflow(preserving: anchor)
                    case .failure(let error): self.pageFailed(page, error)
                    }
                }
            }
            pending = (id, task, token)
        case .tile(let tile):
            let finished: (Result<Data, Error>) -> Void = { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    switch result {
                    case .success(let data):
                        guard let image = djVuRGBImage(data, width: tile.width, height: tile.height) else {
                            self.pageFailed(tile.page, DjVuDecoderClient.Failure.workerStopped)
                            return
                        }
                        self.cache.insert(image, key: tile, keeping: targetTiles)
                        self.document.setNeedsDisplay(tile.frame(in: self.pageFrame(tile.page)))
                        self.requestWork()
                    case .failure(let error):
                        #if DEBUG
                        if error as? DjVuDecoderClient.Failure != .cancelled { self.injectedPageFailure[tile.page] = nil }
                        #endif
                        self.pageFailed(tile.page, error)
                    }
                }
            }
            #if DEBUG
            if let budget = injectedPageFailure[tile.page] {
                let id = client.testWorker(file, index: tile.page, tile: tile.request, exceedsBudget: budget, completion: finished)
                pending = (id, task, token)
                return
            }
            #endif
            let id = client.render(file, index: tile.page, tile: tile.request, completion: finished)
            pending = (id, task, token)
        case .text(let page):
            let id = client.text(file, index: page) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    switch result {
                    case .success(let runs): self.textRuns[page] = runs
                    case .failure(let error) where error as? DjVuDecoderClient.Failure == .cancelled: break
                    case .failure: self.textRuns[page] = [] // Raster remains usable if OCR is damaged.
                    }
                    self.requestWork()
                }
            }
            pending = (id, task, token)
        case .sidebarMeasure(let page):
            let id = client.pageInfo(file, index: page) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    switch result {
                    case .success(let info): self.thumbnailInfo = (page, info)
                    case .failure(let error) where error as? DjVuDecoderClient.Failure == .cancelled: break
                    case .failure: self.sidebar.store(page, image: nil)
                    }
                    self.requestWork()
                }
            }
            pending = (id, task, token)
        case .thumbnail(let page, let tile):
            let id = client.render(file, index: page, tile: tile) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    switch result {
                    case .success(let data):
                        self.sidebar.store(page, image: djVuRGBImage(data, width: tile.width, height: tile.height))
                    case .failure(let error) where error as? DjVuDecoderClient.Failure == .cancelled: break
                    case .failure: self.sidebar.store(page, image: nil)
                    }
                    self.requestWork()
                }
            }
            pending = (id, task, token)
        }
    }

    private func pageFailed(_ page: Int, _ error: Error) {
        let failure = error as? DjVuDecoderClient.Failure
        guard failure != .cancelled else {
            // A session replacement is filtered by its token; cancellation
            // of current work is transient and may be scheduled again.
            requestWork()
            return
        }
        switch failure {
        case .overBudget, .unavailable: failures[page] = error.localizedDescription
        default: failures[page] = "Couldn't render this page."
        }
        cache.remove(page: page)
        document.setNeedsDisplay(pageFrame(page))
        requestWork()
    }

    private func selectText(at point: CGPoint, extending: Bool) {
        guard pageCount > 0 else { return }
        let previous = selection
        defer {
            if let previous { document.setNeedsDisplay(pageFrame(previous.page)) }
            if let selection { document.setNeedsDisplay(pageFrame(selection.page)) }
        }
        if !extending { selection = nil }
        if extending && previous == nil { return }
        let page = (extending ? previous?.page : nil) ?? layout.page(at: point.y, width: pageWidth)
        guard let runs = textRuns[page], let info = layout.info[page], failures[page] == nil else { return }
        let frame = pageFrame(page)
        var closest: (index: Int, distance: CGFloat)?
        for (index, run) in runs.enumerated() {
            let box = run.frame(in: frame, info: info)
            guard !box.isNull else { continue }
            if box.contains(point) { closest = (index, 0); break }
            guard extending else { continue }
            let distance = hypot(max(box.minX - point.x, 0, point.x - box.maxX),
                                 max(box.minY - point.y, 0, point.y - box.maxY))
            if distance < (closest?.distance ?? .infinity) { closest = (index, distance) }
        }
        if let closest { selection = (page, extending ? previous?.start ?? closest.index : closest.index, closest.index) }
    }

    private var selectedText: String? {
        guard let selection, let runs = textRuns[selection.page], failures[selection.page] == nil else { return nil }
        let first = min(selection.start, selection.end)
        let last = max(selection.start, selection.end)
        return (first...last).map { index in
            (index == first ? "" : runs[index].startsLine ? "\n" : " ") + runs[index].text
        }.joined()
    }

    private func draw(_ dirtyRect: NSRect) {
        let dirty = dirtyRect.intersection(visible)
        guard pageCount > 0, !dirty.isNull, !dirty.isEmpty else { return }
        let first = layout.page(at: dirty.minY, width: pageWidth)
        let last = layout.page(at: dirty.maxY, width: pageWidth)
        for page in first...last {
            let rect = pageFrame(page)
            guard rect.intersects(dirty) else { continue }
            NSColor.controlBackgroundColor.setFill()
            rect.fill()
            let tiles = cache.tiles(for: page)
            if !tiles.isEmpty, failures[page] == nil {
                let target = Set(visibleTiles(page))
                for (key, image) in tiles.filter({ !target.contains($0.0) }) + tiles.filter({ target.contains($0.0) }) {
                    let frame = key.frame(in: rect)
                    if frame.intersects(dirty) {
                        image.draw(in: frame, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                    }
                }
                if let selection, selection.page == page, let runs = textRuns[page], let info = layout.info[page] {
                    NSColor.selectedTextBackgroundColor.withAlphaComponent(0.38).setFill()
                    for index in min(selection.start, selection.end)...max(selection.start, selection.end) {
                        let highlight = runs[index].frame(in: rect, info: info)
                        if highlight.intersects(dirty) { highlight.fill(using: .sourceOver) }
                    }
                }
            } else {
                let label = (failures[page] ?? "Page \(page + 1)") as NSString
                label.draw(in: rect.insetBy(dx: 12, dy: 12), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                ])
            }
        }
    }
}

@MainActor
private final class DjVuCanvas: NSView {
    override var isFlipped: Bool { true }
    var status: String? { didSet { needsDisplay = true } }
    var paint: ((NSRect) -> Void)?
    var handleKey: ((NSEvent) -> Bool)?
    var magnifier: ((CGFloat) -> Void)?
    var backingChanged: (() -> Void)?
    var selectText: ((CGPoint, Bool) -> Void)?
    var selectedText: (() -> String?)?
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectText?(convert(event.locationInWindow, from: nil), false)
    }
    override func mouseDragged(with event: NSEvent) {
        selectText?(convert(event.locationInWindow, from: nil), true)
    }
    @objc func copy(_ sender: Any?) { _ = copySelection(to: .general) }
    func copySelection(to pasteboard: NSPasteboard) -> Bool {
        guard let text = selectedText?(), !text.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
    override func keyDown(with event: NSEvent) {
        if handleKey?(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "c", copySelection(to: .general) { return true }
        if event.modifierFlags.contains(.command), handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func magnify(with event: NSEvent) { magnifier?(event.magnification) }
    override func viewDidChangeBackingProperties() { backingChanged?() }

    override func draw(_ dirtyRect: NSRect) {
        if let status {
            (status as NSString).draw(in: bounds.insetBy(dx: 20, dy: 20), withAttributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor,
            ])
        } else { paint?(dirtyRect) }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
