import AppKit
import BookLookKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var preview: BookPreview?

    override func loadView() {
        let root = NSView()
        root.autoresizingMask = [.width, .height]
        view = root
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        detachPreview()
    }

    private func detachPreview() {
        guard let preview else { return }
        self.preview = nil
        preview.stop()
        preview.controller.view.removeFromSuperview()
        preview.controller.removeFromParent()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        detachPreview()
        let preview = BookPreview(url: url)
        self.preview = preview
        let child = preview.controller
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
        // Leave preferredContentSize unset: Quick Look owns the live viewport.
        preview.open(url)
    }
}
