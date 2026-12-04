import AppKit

@MainActor
final class SetupViewController: NSViewController {
    static let windowSize = NSSize(width: 520, height: 230)

    override func loadView() {
        let content = NSView(frame: NSRect(origin: .zero, size: Self.windowSize))
        let heading = NSTextField(labelWithString: "BookLook")
        heading.font = .systemFont(ofSize: 26, weight: .semibold)
        let instructions = NSTextField(wrappingLabelWithString:
            "In System Settings → General → Login Items & Extensions → Quick Look, enable the BookLook preview extension.")
        let usage = NSTextField(wrappingLabelWithString:
            "Then select an EPUB or DjVu in Finder and press Space to open Quick Look.")
        usage.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [heading, instructions, usage])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            instructions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            usage.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = content
    }
}
