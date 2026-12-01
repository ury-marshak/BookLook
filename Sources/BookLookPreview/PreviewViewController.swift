import AppKit
import BookLookKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var preview: PlaceholderPreviewController?

    override func loadView() {
        view = NSView()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        preview?.view.removeFromSuperview()
        preview?.removeFromParent()
        preview = nil

        let child = PlaceholderPreviewController(file: try BookFile(url: url))
        addChild(child)
        let content = child.view
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        preferredContentSize = child.preferredContentSize
        preview = child
    }
}
