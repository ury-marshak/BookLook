import AppKit

@MainActor
final class DjVuSidebar: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Page"))
    private var count = 0
    private var followedRow = -1
    private var images: [Int: NSImage] = [:]
    private var unavailable = Set<Int>()
    private var order: [Int] = []
    var onJump: ((Int) -> Void)?
    var onBrowse: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 100
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("DjVu page thumbnails")
        table.style = .sourceList
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
        backgroundColor = .controlBackgroundColor
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(browsed),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func reset(count: Int) {
        self.count = count
        followedRow = -1
        images.removeAll()
        unavailable.removeAll()
        order.removeAll()
        table.reloadData()
    }

    var visiblePages: [Int] {
        guard !isHidden, contentSize.height > 1, count > 0 else { return [] }
        let rows = table.rows(in: table.visibleRect)
        guard rows.location != NSNotFound, rows.location < count else { return [] }
        return Array(rows.location..<min(count, rows.location + min(24, rows.length)))
    }

    func follow(_ row: Int) {
        guard !isHidden, row >= 0, row < count, row != followedRow else { return }
        followedRow = row
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func canRequest(_ page: Int) -> Bool { images[page] == nil && !unavailable.contains(page) }

    func store(_ page: Int, image: NSImage?) {
        order.removeAll { $0 == page }
        order.append(page)
        if let image { images[page] = image } else { unavailable.insert(page) }
        if order.count > 24 {
            let old = order.removeFirst()
            images[old] = nil
            unavailable.remove(old)
        }
        if let row = table.view(atColumn: 0, row: page, makeIfNecessary: false) as? ThumbnailRow {
            row.configure(page: page, image: image)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("ThumbnailRow")
        let view = table.makeView(withIdentifier: id, owner: self) as? ThumbnailRow ?? ThumbnailRow(frame: .zero)
        view.identifier = id
        view.configure(page: row, image: images[row])
        return view
    }

    @objc private func clicked() {
        let row = table.clickedRow
        if row >= 0 { onJump?(row) }
    }

    @objc private func browsed() { onBrowse?() }

    #if DEBUG
    var selectedPage: Int { table.selectedRow }
    func browse(to row: Int) { table.scrollRowToVisible(row) }
    func activate(_ row: Int) { onJump?(row) }
    func hasImage(_ row: Int) -> Bool { images[row] != nil }
    #endif
}

@MainActor
private final class ThumbnailRow: NSTableCellView {
    private let thumbnail = NSImageView()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        let stack = NSStackView(views: [thumbnail, label])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 2
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .labelColor
        label.alignment = .center
        textField = label
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.heightAnchor.constraint(equalToConstant: 76),
            thumbnail.widthAnchor.constraint(equalToConstant: 94),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor }
    }

    func configure(page: Int, image: NSImage?) {
        label.stringValue = "\(page + 1)"
        // Use a template glyph while loading, without recoloring rendered scans.
        thumbnail.image = image ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        setAccessibilityLabel("Page \(page + 1)")
    }
}
