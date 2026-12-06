import AppKit
import BookLookKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    typealias DisplayCandidates = (window: QuickLookDisplayGeometry?, main: QuickLookDisplayGeometry?,
                                   primary: QuickLookDisplayGeometry?)
    static let initialSizingBudget: Duration = .milliseconds(250)

    private var preview: BookPreview?
    private var preparation = UUID()
    #if DEBUG
    var makePreview: (URL) -> BookPreview = { BookPreview(url: $0) }
    var testDisplayCandidates: (() -> DisplayCandidates)?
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
        let deadline = ContinuousClock.now + Self.initialSizingBudget
        let display = displayGeometry()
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
        // Clear the previous file’s hint while this file’s metadata is pending.
        // The final size is only a preference; Quick Look owns the live viewport.
        setInitialSize(.zero)
        let hint: NSSize?
        switch preview {
        case .epub(let reader):
            hint = await reader.openForQuickLook(url, until: deadline, display: display)
        case .djvu(let reader):
            let size = await reader.openForQuickLook(url, until: deadline, display: display)
            hint = .now < deadline ? size : nil
        }
        if Task.isCancelled {
            if self.preparation == preparation { detachPreview() }
            throw CancellationError()
        }
        guard self.preparation == preparation, let hint else { return }
        setInitialSize(hint)
    }

    private func displayGeometry() -> QuickLookDisplayGeometry? {
        let screens: DisplayCandidates
        #if DEBUG
        screens = testDisplayCandidates?() ?? currentScreens()
        #else
        screens = currentScreens()
        #endif
        return QuickLookDisplayGeometry.preferred(window: screens.window, main: screens.main, primary: screens.primary)
    }

    private func currentScreens() -> DisplayCandidates {
        func geometry(_ screen: NSScreen?) -> QuickLookDisplayGeometry? {
            screen.flatMap { QuickLookDisplayGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        }
        return (geometry(view.window?.screen), geometry(NSScreen.main), geometry(NSScreen.screens.first))
    }

    private func setInitialSize(_ size: NSSize) {
        if preferredContentSize != size { preferredContentSize = size }
    }
}
