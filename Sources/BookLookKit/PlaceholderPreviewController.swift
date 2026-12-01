import AppKit

@MainActor
public final class PlaceholderPreviewController: NSViewController {
    public static let defaultSize = NSSize(width: 720, height: 420)
    private let file: BookFile

    public init(file: BookFile) {
        self.file = file
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = Self.defaultSize
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    public override func loadView() {
        let container = PreviewBackgroundView(frame: NSRect(origin: .zero, size: Self.defaultSize))

        let heading = NSTextField(labelWithString: "BookLook works")
        heading.font = .systemFont(ofSize: 28, weight: .semibold)
        let name = NSTextField(wrappingLabelWithString: file.name)
        name.font = .systemFont(ofSize: 16)
        name.lineBreakMode = .byCharWrapping
        let size = NSTextField(labelWithString: file.formattedSize)
        size.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [heading, name, size])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            name.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = container
    }
}

private final class PreviewBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
