import AppKit
import OSLog

@MainActor
final class EPUBSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let keyLog = Logger(subsystem: "local.booklook", category: "EPUBSidebarKeys")
    var onTOC: ((EPUBTarget, Int) -> Void)?
    var onPage: ((Int) -> Void)?
    let modeControl = EPUBSidebarModeControl(images: [
        NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Contents") ?? NSImage(),
        NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Thumbnails") ?? NSImage(),
    ], trackingMode: .selectOne, target: nil, action: nil)
    var onThumbnailDemand: (() -> Void)? {
        didSet { requestThumbnailDemand() }
    }

    private struct ContentsRow {
        let title: String
        let target: EPUBTarget?
        let depth: Int
    }

    private var showsThumbnails = false
    private let scrollView = NSScrollView()
    private let pageLabel = NSTextField(labelWithString: "")
    private let table = EPUBSidebarTable()
    private var contents: [ContentsRow] = []
    private var currentContentsRow: Int?
    private var currentPage = 0
    private var pageCount = 0
    private var synchronizingSelection = false

    private var thumbnails: [Int: NSImage] = [:]
    private var thumbnailLRU: [Int] = []
    private var demandPending = false
    private var lastDemand: [Int]?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let column = NSTableColumn(identifier: .init("Entry"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autoresizingMask = .width
        table.allowsTypeSelect = false
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(activateClickedRow)
        table.setAccessibilityLabel("Contents")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(visibleRowsChanged),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)

        modeControl.setAccessibilityLabel("Sidebar mode")
        modeControl.setToolTip("Contents", forSegment: 0)
        modeControl.setToolTip("Thumbnails", forSegment: 1)
        pageLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        pageLabel.textColor = .secondaryLabelColor
        let divider = NSBox()
        divider.boxType = .separator
        for child in [modeControl, scrollView, pageLabel, divider] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            modeControl.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            modeControl.centerXAnchor.constraint(equalTo: centerXAnchor),
            scrollView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: pageLabel.topAnchor, constant: -6),
            pageLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            pageLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Flatten the tree once; send only row IDs and fragment strings to the reader shell.
    func setTOC(_ toc: [EPUBTOCEntry]) -> [String: [[String: Any]]] {
        contents = []
        currentContentsRow = nil
        var anchors: [String: [[String: Any]]] = [:]
        func append(_ entries: [EPUBTOCEntry], depth: Int) {
            for entry in entries {
                if let target = entry.target {
                    anchors[target.path, default: []].append([
                        "row": contents.count, "fragment": target.fragment as Any? ?? NSNull(),
                    ])
                }
                contents.append(ContentsRow(title: entry.title, target: entry.target, depth: depth))
                append(entry.children, depth: depth + 1)
            }
        }
        append(toc, depth: 0)
        if !showsThumbnails {
            reloadRows()
        }
        return anchors
    }

    /// Pages are one-based, like the reader's page indicator.
    func updatePosition(contentsRow: Int?, updatingContents: Bool, page: Int, pageCount: Int) {
        let count = max(0, pageCount)
        let page = count == 0 ? 0 : min(max(1, page), count)
        let countChanged = self.pageCount != count
        let nextRow = updatingContents ? contentsRow : currentContentsRow
        guard currentContentsRow != nextRow || currentPage != page || countChanged else { return }
        currentContentsRow = nextRow
        if currentPage != page || countChanged {
            pageLabel.stringValue = count > 0 ? "\(page) of \(count)" : ""
        }
        currentPage = page
        self.pageCount = count
        if countChanged {
            thumbnailLRU.removeAll { page in
                guard page > count else { return false }
                thumbnails.removeValue(forKey: page)
                return true
            }
            if showsThumbnails {
                synchronizingSelection = true
                table.noteNumberOfRowsChanged()
                synchronizingSelection = false
            }
        }
        if showsThumbnails || updatingContents { syncSelection() }
        if showsThumbnails { requestThumbnailDemand() }
    }

    /// Take demand from the clipped table, not from the reading selection.
    var thumbnailPages: [Int] {
        guard showsThumbnails, window != nil, !isHiddenOrHasHiddenAncestor else { return [] }
        let visible = scrollView.documentVisibleRect
        guard !visible.isEmpty else { return [] }
        let range = table.rows(in: visible)
        guard range.location != NSNotFound, range.location < pageCount else { return [] }
        let rows = (range.location..<min(NSMaxRange(range), pageCount)).filter {
            table.rect(ofRow: $0).intersects(visible)
        }
        let selected = table.selectedRow
        let ordered = rows.contains(selected) ? [selected] + rows.filter { $0 != selected } : rows
        return ordered.prefix(20).map { $0 + 1 }
    }

    func setThumbnail(_ image: NSImage, page: Int) {
        guard page >= 1, page <= pageCount else { return }
        thumbnails[page] = image
        touchThumbnail(page)
        if thumbnailLRU.count > 20 {
            let oldest = thumbnailLRU.removeFirst()
            thumbnails.removeValue(forKey: oldest)
            refreshThumbnailRow(oldest)
        }
        refreshThumbnailRow(page)
    }

    func hasThumbnail(for page: Int) -> Bool { thumbnails[page] != nil }

    func clearThumbnails() {
        let cached = thumbnailLRU
        thumbnails.removeAll()
        thumbnailLRU.removeAll()
        for page in cached { refreshThumbnailRow(page) }
        requestThumbnailDemand()
    }

    override func viewDidHide() {
        super.viewDidHide()
        requestThumbnailDemand()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        requestThumbnailDemand()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        requestThumbnailDemand()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        showsThumbnails ? pageCount : contents.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        showsThumbnails ? (0..<pageCount).contains(row) : contents.indices.contains(row) && contents[row].target != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if showsThumbnails {
            guard (0..<pageCount).contains(row) else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("Thumbnail")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? EPUBThumbnailCell
                ?? EPUBThumbnailCell()
            cell.identifier = identifier
            let page = row + 1
            let image = thumbnails[page]
            if image != nil { touchThumbnail(page) }
            cell.configure(page: page, image: image)
            return cell
        }

        guard contents.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("Contents")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? EPUBContentsCell
            ?? EPUBContentsCell()
        cell.identifier = identifier
        let entry = contents[row]
        cell.configure(title: entry.title, depth: entry.depth, isGroup: entry.target == nil)
        return cell
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        // Reusable cells must not keep evicted images alive while offscreen.
        (rowView.view(atColumn: 0) as? EPUBThumbnailCell)?.artwork.image = nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !synchronizingSelection else { return }
        if showsThumbnails { scheduleThumbnailDemand() }
        // Mouse action handles clicks, including on an already selected row.
        if !table.isHandlingClick { activate(row: table.selectedRow) }
    }

    func setThumbnailMode(_ enabled: Bool) {
        guard showsThumbnails != enabled else { return }
        showsThumbnails = enabled
        table.setAccessibilityLabel(enabled ? "Page Thumbnails" : "Contents")
        table.onStep = enabled ? { [weak self] direction in self?.stepPage(direction) } : nil
        reloadRows()
        if table.numberOfRows > 0 { table.scrollRowToVisible(max(0, table.selectedRow)) }
        requestThumbnailDemand()
    }

    var hasListFocus: Bool { window?.firstResponder === table }

    @discardableResult
    func focusList() -> Bool {
        guard !isHiddenOrHasHiddenAncestor, let window else { return false }
        window.makeFirstResponder(table)
        let focused = hasListFocus
        Self.keyLog.debug("Sidebar focus request: list focused = \(focused, privacy: .public)")
        return focused
    }

    func handleThumbnailArrow(_ event: NSEvent) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, event.window === window, window != nil,
              event.keyCode == 125 || event.keyCode == 126 else { return false }
        let handled = table.handleStep(event)
        Self.keyLog.debug("Arrow delivered to preview: list focused = \(self.hasListFocus, privacy: .public), consumed = \(handled, privacy: .public)")
        return handled
    }

    @objc private func activateClickedRow() {
        if showsThumbnails { focusList() }
        activate(row: table.clickedRow)
    }

    private func activate(row: Int) {
        guard row >= 0 else { return }
        if showsThumbnails {
            guard row < pageCount else { return }
            onPage?(row + 1)
        } else if contents.indices.contains(row), let target = contents[row].target {
            onTOC?(target, row)
        }
    }

    private func stepPage(_ direction: Int) {
        guard pageCount > 0 else { return }
        let row = table.selectedRow >= 0 ? table.selectedRow : currentPage - 1
        let next = min(max(0, row + direction), pageCount - 1)
        guard row != next else { return }
        selectRow(next)
        table.scrollRowToVisible(next)
        activate(row: next)
        scheduleThumbnailDemand()
    }

    private func reloadRows() {
        synchronizingSelection = true
        table.deselectAll(nil)
        table.reloadData()
        table.rowHeight = showsThumbnails ? 128 : 24
        synchronizingSelection = false
        syncSelection()
    }

    private func syncSelection() {
        if showsThumbnails {
            selectRow(currentPage - 1)
        } else {
            selectRow(currentContentsRow.flatMap { contents.indices.contains($0) ? $0 : nil } ?? -1)
        }
    }

    private func selectRow(_ row: Int) {
        guard table.selectedRow != row else { return }
        synchronizingSelection = true
        if row >= 0 {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        synchronizingSelection = false
    }

    private func refreshThumbnailRow(_ page: Int) {
        guard showsThumbnails, page <= table.numberOfRows,
              let cell = table.view(atColumn: 0, row: page - 1, makeIfNecessary: false) as? EPUBThumbnailCell else {
            return
        }
        cell.configure(page: page, image: thumbnails[page])
    }

    private func touchThumbnail(_ page: Int) {
        if let index = thumbnailLRU.firstIndex(of: page) { thumbnailLRU.remove(at: index) }
        thumbnailLRU.append(page)
    }

    @objc private func visibleRowsChanged() {
        if showsThumbnails { scheduleThumbnailDemand() }
    }

    private func requestThumbnailDemand() {
        lastDemand = nil
        scheduleThumbnailDemand()
    }

    private func scheduleThumbnailDemand() {
        guard !demandPending else { return }
        demandPending = true
        // Coalesce clip-view and selection changes; never call the reader during table layout.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.demandPending = false
            let pages = self.thumbnailPages
            guard pages != self.lastDemand else { return }
            self.lastDemand = pages
            self.onThumbnailDemand?()
        }
    }
}

@MainActor
private final class EPUBSidebarTable: NSTableView {
    var onStep: ((Int) -> Void)?
    private(set) var isHandlingClick = false

    override func mouseDown(with event: NSEvent) {
        if onStep != nil { window?.makeFirstResponder(self) }
        isHandlingClick = true
        defer { isHandlingClick = false }
        super.mouseDown(with: event)
    }

    func handleStep(_ event: NSEvent) -> Bool {
        guard (event.keyCode == 125 || event.keyCode == 126),
              window?.firstResponder === self, let onStep, !isHiddenOrHasHiddenAncestor,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        onStep(event.keyCode == 125 ? 1 : -1)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if handleStep(event) { return }
        if event.isQuickLookNavigationKey {
            nextResponder?.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class EPUBSidebarModeControl: NSSegmentedControl {
    override func keyDown(with event: NSEvent) {
        if event.isQuickLookNavigationKey {
            nextResponder?.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }
}

private extension NSEvent {
    var isQuickLookNavigationKey: Bool {
        switch keyCode {
        case 49, 53, 123...126: return true  // Space, Escape, and arrow keys
        default: return false
        }
    }
}

@MainActor
private final class EPUBContentsCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private var indent: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        textField = label
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        indent = label.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([
            indent,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, depth: Int, isGroup: Bool) {
        label.stringValue = title
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isGroup ? .semibold : .regular)
        label.textColor = isGroup ? .secondaryLabelColor : .labelColor
        indent.constant = 8 + CGFloat(min(depth, 8)) * 12
        toolTip = title
        setAccessibilityLabel(title)
        setAccessibilityDisclosureLevel(depth)
    }
}

@MainActor
private final class EPUBThumbnailCell: NSTableCellView {
    let artwork = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var placeholderCenter: NSLayoutConstraint!
    private var artworkCaption: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        imageView = artwork
        textField = caption
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.setAccessibilityElement(false)
        caption.alignment = .center
        for view in [artwork, caption] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        placeholderCenter = caption.centerYAnchor.constraint(equalTo: centerYAnchor)
        artworkCaption = caption.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        NSLayoutConstraint.activate([
            artwork.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            artwork.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -4),
            artwork.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            artwork.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(page: Int, image: NSImage?) {
        caption.stringValue = "Page \(page)"
        setAccessibilityLabel(caption.stringValue)
        artwork.image = image
        artwork.isHidden = image == nil
        placeholderCenter.isActive = false
        artworkCaption.isActive = false
        if image == nil {
            placeholderCenter.isActive = true
        } else {
            artworkCaption.isActive = true
        }
    }
}
