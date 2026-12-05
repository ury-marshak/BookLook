import AppKit
import BookLookKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var preview: BookPreview?
    private var preparation = UUID()
    #if DEBUG
    var makePreview: (URL) -> BookPreview = { BookPreview(url: $0) }
    #endif

    override func loadView() {
        let root = NSView()
        root.autoresizingMask = [.width, .height]
        view = root
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        preparation = UUID()
        detachPreview()
        setInitialSize(.zero)
    }

    private func detachPreview() {
        guard let preview else { return }
        self.preview = nil
        preview.stop()
        preview.controller.view.removeFromSuperview()
        preview.controller.removeFromParent()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .milliseconds(250)
        let preparation = UUID()
        self.preparation = preparation
        detachPreview()
        #if DEBUG
        let preview = makePreview(url)
        #else
        let preview = BookPreview(url: url)
        #endif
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
        // Request an initial content size only; Quick Look owns the live viewport.
        switch preview {
        case .epub(let reader):
            setInitialSize(EPUBPreviewController.preferredQuickLookContentSize)
            reader.open(url)
        case .djvu(let reader):
            setInitialSize(.zero) // Do not expose the previous file’s hint while awaiting metadata.
            let hint = await reader.openForQuickLook(url, until: deadline)
            guard self.preparation == preparation, !Task.isCancelled, .now < deadline else { return }
            if let hint { setInitialSize(hint) }
        }
    }

    private func setInitialSize(_ size: NSSize) {
        if preferredContentSize != size { preferredContentSize = size }
    }
}
