import AppKit

/// Owns a single numbered document and the native view of its current window.
@MainActor
public final class DjVuPreviewController: NSViewController {
    private static let sidebarWidth: CGFloat = 126
    private static let sidebarSpacing: CGFloat = 1
    private static let footerHeight: CGFloat = 26

    static func quickLookContentSize(firstPage info: DjVuDecoderClient.PageInfo,
                                     display: QuickLookDisplayGeometry? = nil) -> NSSize? {
        guard info.width > 0, info.height > 0, (0...3).contains(info.rotation) else { return nil }
        // PageInfo is already in displayed orientation. Use points, not scan DPI.
        let page = CGSize(width: info.width, height: info.height)
        let padding = 2 * DjVuPageLayout.margin
        let side = sidebarWidth + sidebarSpacing
        let vertical = padding + footerHeight
        let limit = display?.contentLimit ?? CGSize(width: 720 + padding + side, height: 720 + vertical)
        let fit = QuickLookArtworkFit(sidebar: side, verticalChrome: vertical,
                                     minimumHorizontalPadding: padding, horizontalPaddingFraction: 0)
        guard var size = fit.contentSize(artwork: page, limit: limit, integralArtwork: display == nil),
              size.width - side - padding >= 240 else { return nil }
        // Width-fit must not crop very tall scans. For very wide scans a little blank
        // space below the page keeps the reader useful, without exceeding the budget.
        size.height = max(240 + vertical, size.height)
        if display != nil { size.height = min(limit.height, size.height) }
        return size
    }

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
    private var initialSizeReply: (deadline: ContinuousClock.Instant,
                                   continuation: CheckedContinuation<DjVuDecoderClient.PageInfo?, Never>)?
    private var initialSizeTimer: Task<Void, Never>?
    #if DEBUG
    var testOpenCount: Int?
    var testMeasurePage: ((Int, @escaping (Result<DjVuDecoderClient.PageInfo, Error>) -> Void) -> Void)?
    #endif
    private enum Work: Equatable {
        case measure(Int)
        case raster(Int, [DjVuTileKey])
        case sidebarMeasure(Int)
        case text(Int)
        case thumbnail(Int, DjVuDecoderClient.Tile)
    }
    private var pending: (id: UUID, work: Work, token: UUID)?
    private var cancellingRaster = false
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
        content.spacing = Self.sidebarSpacing
        content.addArrangedSubview(sidebar)
        content.addArrangedSubview(scroll)
        sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth).isActive = true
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
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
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
        document.addSubview(document.viewport)
        document.viewport.paint = { [weak self] in self?.draw($0) }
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
        document.viewport.status = "Opening DjVu…"
        reflow()
        let generation = self.generation
        // A file provider may take time to open the selected file. Do not hold
        // the main actor or the Quick Look size timer while acquiring its fd.
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try FileHandle(forReadingFrom: url) }
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                switch result {
                case .success(let file): self.startDocument(file, generation: generation)
                case .failure(let error): self.showDocumentError(error)
                }
            }
        }
    }

    private func startDocument(_ file: FileHandle, generation: UUID) {
        let client = DjVuDecoderClient()
        self.file = file
        self.client = client
        let ready: (Result<DjVuDecoderClient.PageCount, Error>) -> Void = { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                switch result {
                case .success(let response):
                    self.document.viewport.status = nil
                    self.layout = DjVuPageLayout(count: response.count)
                    self.sidebar.reset(count: response.count)
                    self.reflow()
                case .failure(let error): self.showDocumentError(error)
                }
            }
        }
        #if DEBUG
        if let count = testOpenCount {
            ready(.success(.init(count: count, workerPID: 0)))
            return
        }
        #endif
        client.pageCount(file, completion: ready)
    }

    /// Use the first layout measurement for the initial Quick Look hint, even
    /// if the remote host has not supplied viewport bounds yet.
    public func openForQuickLook(_ url: URL, until deadline: ContinuousClock.Instant,
                                 display: QuickLookDisplayGeometry? = nil) async -> NSSize? {
        guard !Task.isCancelled else { return nil }
        open(url)
        let generation = self.generation
        let info: DjVuDecoderClient.PageInfo? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, .now < deadline else {
                    continuation.resume(returning: nil)
                    return
                }
                initialSizeReply = (deadline, continuation)
                initialSizeTimer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard let self, self.generation == generation else { return }
                    self.finishInitialSize()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                self.finishInitialSize()
            }
        }
        return info.flatMap { Self.quickLookContentSize(firstPage: $0, display: display) }
    }

    private func finishInitialSize(_ info: DjVuDecoderClient.PageInfo? = nil) {
        guard let reply = initialSizeReply else { return }
        initialSizeReply = nil
        initialSizeTimer?.cancel()
        initialSizeTimer = nil
        reply.continuation.resume(returning: .now < reply.deadline ? info : nil)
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
        let scale = min(1, fit, CGFloat(DjVuRasterBatch.maximumTileSide) / CGFloat(max(info.width, info.height)))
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
        finishInitialSize()
        client?.close()
        client = nil
        file = nil
        pending = nil
        cancellingRaster = false
        failures = [:]
        cache = DjVuTileCache()
        settle?.cancel()
        settle = nil
        zoom = 1
        #if DEBUG
        injectedPageFailure.removeAll()
        testRasterCommitCount = 0
        testLastRasterCommit = nil
        #endif
        layout = DjVuPageLayout(count: 0)
        thumbnailInfo = nil
        textRuns = [:]
        selection = nil
        sidebar.reset(count: 0)
        guard isViewLoaded else { return }
        document.viewport.status = nil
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
    public private(set) var testRasterCommitCount = 0
    public private(set) var testLastRasterCommit: (page: Int, tiles: Int, worker: Int32)?
    public var testPendingRaster: (page: Int, tiles: Int, id: UUID)? {
        guard let pending, case .raster(let page, let tiles) = pending.work, !cancellingRaster else { return nil }
        return (page + 1, tiles.count, pending.id)
    }
    public func testScrollBy(_ points: CGFloat) { scrollTo(y: visible.minY + points); scrolled() }
    public func testScrollHorizontallyBy(_ points: CGFloat) {
        scrollTo(y: visible.minY, x: visible.minX + points)
        scrolled()
    }
    public func testHoldRaster(_ page: Int) { if page > 0 { injectedPageFailure[page - 1] = .hold } }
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
    public var testViewportFrame: CGRect { document.viewport.frame }
    public var testViewportMatchesClip: Bool {
        let rect = document.convert(scroll.contentView.bounds, from: scroll.contentView)
        return !rect.isEmpty && document.viewport.frame == rect && document.viewport.bounds.size == rect.size
    }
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
        injectedPageFailure[page - 1] = budget ? .budget : .crash
    }
    private var injectedPageFailure: [Int: DjVuDecoderClient.RasterTest] = [:]
    #endif

    private var viewportPageWidth: CGFloat { max(1, scroll.contentSize.width - 2 * DjVuPageLayout.margin) }
    private var visible: CGRect { scroll.contentView.bounds }
    private var currentIndex: Int {
        layout.page(at: visible.minY + 0.5, width: pageWidth)
    }

    private func showDocumentError(_ error: Error) {
        openError = error
        finishInitialSize()
        document.viewport.status = error.localizedDescription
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
        guard !adjusting else { return }
        let viewport = document.viewport
        let frame = document.convert(scroll.contentView.bounds, from: scroll.contentView)
        if viewport.frame != frame { viewport.frame = frame }
        viewport.needsDisplay = true
        guard pageCount > 0 else { return }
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

    private func rasterPlan(for candidates: [Int]) -> (work: [Work], visible: Set<DjVuTileKey>) {
        var work: [Work] = []
        var targetTiles: Set<DjVuTileKey> = []
        var targetBytes = 0
        for page in candidates where failures[page] == nil {
            if layout.info[page] == nil { work.append(.measure(page)); continue }
            guard settle == nil else { continue }
            let frame = pageFrame(page)
            let viewport = visible
            let tiles = visibleTiles(page).sorted { lhs, rhs in
                func distance(_ tile: DjVuTileKey) -> CGFloat {
                    let rect = tile.frame(in: frame)
                    return hypot(rect.midX - viewport.midX, rect.midY - viewport.midY)
                }
                return distance(lhs) < distance(rhs)
            }
            var missing: [DjVuTileKey] = []
            var selected = 0
            for tile in tiles where selected < DjVuRasterBatch.maximumTiles && targetBytes + tile.byteCount <= DjVuTileCache.budget {
                targetTiles.insert(tile)
                targetBytes += tile.byteCount
                selected += 1
                if !cache.contains(tile) { missing.append(tile) }
            }
            if !missing.isEmpty { work.append(.raster(page, missing)) }
        }
        return (work, targetTiles)
    }

    private var visiblePages: ClosedRange<Int> {
        layout.page(at: visible.minY, width: pageWidth)...layout.page(at: visible.maxY, width: pageWidth)
    }

    private var viewportCandidates: [Int] { [currentIndex] + visiblePages.filter { $0 != currentIndex } }

    private func startMeasurement(_ page: Int, client: DjVuDecoderClient, file: FileHandle) {
        let generation = self.generation
        let token = UUID()
        let measured: (Result<DjVuDecoderClient.PageInfo, Error>) -> Void = { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == generation, self.pending?.token == token else { return }
                self.pending = nil
                switch result {
                case .success(let info):
                    let anchor = self.layout.anchor(at: self.visible.minY, width: self.pageWidth)
                    self.layout.measure(page, info)
                    if page == 0 { self.finishInitialSize(info) }
                    self.reflow(preserving: anchor)
                case .failure(let error):
                    if page == 0 { self.finishInitialSize() }
                    self.pageFailed(page, error)
                }
            }
        }
        #if DEBUG
        if let testMeasurePage {
            pending = (UUID(), .measure(page), token)
            testMeasurePage(page, measured)
            return
        }
        #endif
        let id = client.pageInfo(file, index: page, completion: measured)
        pending = (id, .measure(page), token)
    }

    private func requestWork() {
        guard !snapshotOnly else { return }
        guard let client, let file, pageCount > 0 else { return }
        // Before Quick Look commits its initial size, measure page one as the
        // first normal layout job; that result also serves the raster planner.
        if initialSizeReply != nil, layout.info[0] == nil, failures[0] == nil {
            if pending == nil { startMeasurement(0, client: client, file: file) }
            return
        }
        guard visible.width > 1, visible.height > 1 else { return }
        let pages = visiblePages
        let candidates = viewportCandidates
        cache.evict(outside: max(0, pages.lowerBound - 1)...min(pageCount - 1, pages.upperBound + 1))
        let textPages = Set(candidates.prefix(4))
        textRuns = textRuns.filter { textPages.contains($0.key) }
        if let selection, !textPages.contains(selection.page) { self.selection = nil }
        let plan = rasterPlan(for: candidates)
        var tasks = plan.work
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
            if case .raster(_, let tiles) = pending.work {
                if cancellingRaster { return }
                // Small pans can change order or add an edge tile without making
                // the existing batch obsolete. Leave it running if still useful.
                if tiles.contains(where: plan.visible.contains), cache.canFit(tiles, keeping: plan.visible) { return }
                cancellingRaster = true
                client.cancel(pending.id)
                // Drain the raster reply before dispatching another one in this view.
                return
            }
            if tasks.contains(pending.work) { return }
            client.cancel(pending.id)
            self.pending = nil
        }
        guard let task = tasks.first else { return }
        let generation = self.generation
        let token = UUID()
        switch task {
        case .measure(let page):
            startMeasurement(page, client: client, file: file)
        case .raster(let page, let tiles):
            let pages = [DjVuDecoderClient.PageRender(index: page, tiles: tiles.map(\.request))]
            let finished: (Result<DjVuDecoderClient.RasterReply, Error>) -> Void = { [weak self] result in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.pending?.token == token else { return }
                    self.pending = nil
                    let obsolete = self.cancellingRaster
                    self.cancellingRaster = false
                    // Release the reply before scheduling the next raster request.
                    defer { Task { @MainActor [weak self] in self?.requestWork() } }
                    guard !obsolete else { return }
                    let live = self.rasterPlan(for: self.viewportCandidates).visible
                    guard tiles.contains(where: live.contains) else { return }
                    self.finishRaster(result, page: page, tiles: tiles, keeping: live)
                }
            }
            #if DEBUG
            if let fault = injectedPageFailure[page] {
                let id = client.testRaster(file, pages: pages, fault: fault, slot: 0, completion: finished)
                pending = (id, task, token)
                return
            }
            #endif
            let id = client.render(file, pages: pages, completion: finished)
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
                    case .failure(let error) where error as? DjVuDecoderClient.Failure == .overBudget:
                        self.sidebar.store(page, image: nil)
                        self.pageFailed(page, error)
                        return
                    case .failure: self.sidebar.store(page, image: nil)
                    }
                    self.requestWork()
                }
            }
            pending = (id, task, token)
        }
    }

    private func finishRaster(_ result: Result<DjVuDecoderClient.RasterReply, Error>, page: Int,
                              tiles: [DjVuTileKey], keeping live: Set<DjVuTileKey>) {
        do {
            let reply = try result.get()
            if let failure = reply.pages.first?.failure ?? reply.failure { throw failure }
            guard cache.reserve(tiles, keeping: live, fallbackPages: visiblePages) else { return }
            defer { document.viewport.needsDisplay = true }
            var images: [NSImage] = []
            for (ordinal, tile) in tiles.enumerated() {
                guard let pixels = reply.pixels(page: page, tile: ordinal),
                      let image = djVuRGBImage(pixels, width: tile.width, height: tile.height) else {
                    throw DjVuDecoderClient.Failure.workerStopped
                }
                images.append(image)
            }
            cache.commit(tiles, images: images)
            // Provisional pixels are only needed until settled tiles cover the viewport.
            // Do not draw two complete rasters in the same backing store.
            if let target = tiles.first, visibleTiles(page).allSatisfy(cache.contains) {
                cache.discardProvisional(for: target)
            }
            #if DEBUG
            testRasterCommitCount += 1
            testLastRasterCommit = (page + 1, tiles.count, reply.workerPID)
            #endif
        } catch {
            guard error as? DjVuDecoderClient.Failure != .cancelled else { return }
            #if DEBUG
            injectedPageFailure[page] = nil
            #endif
            pageFailed(page, error, schedule: false)
        }
    }

    private func pageFailed(_ page: Int, _ error: Error, schedule: Bool = true) {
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
        if pageFrame(page).intersects(visible) { document.viewport.needsDisplay = true }
        if schedule { requestWork() }
    }

    private func selectText(at point: CGPoint, extending: Bool) {
        guard pageCount > 0 else { return }
        let previous = selection
        defer {
            if previous != nil || selection != nil { document.viewport.needsDisplay = true }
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
    let viewport = DjVuViewport(frame: .zero)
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
}

/// Paint in viewport-local coordinates, not the tall scroll document's backing layer.
/// Invalidating the whole bounded surface replaces its previously recorded tiles.
@MainActor
private final class DjVuViewport: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var status: String? { didSet { needsDisplay = true } }
    var paint: ((NSRect) -> Void)?

    // The scroll document still owns selection, keyboard and gesture handling.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        if let status {
            (status as NSString).draw(in: bounds.insetBy(dx: 20, dy: 20), withAttributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor,
            ])
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let origin = frame.origin
        context.saveGState()
        context.translateBy(x: -origin.x, y: -origin.y)
        paint?(dirtyRect.offsetBy(dx: origin.x, dy: origin.y))
        context.restoreGState()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
