import AppKit
import BookLookKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private let preview = EPUBPreviewController()

    override func loadView() {
        let root = NSView()
        root.autoresizingMask = [.width, .height]
        view = root
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        preview.stop()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        if preview.parent == nil {
            addChild(preview)
            let content = preview.view
            content.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.topAnchor.constraint(equalTo: view.topAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        // Leave preferredContentSize unset: Quick Look owns the live viewport.
        preview.open(url)
    }
}
