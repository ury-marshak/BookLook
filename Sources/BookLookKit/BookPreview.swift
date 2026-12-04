import AppKit

public enum BookPreviewFormat: Equatable {
    case epub, djvu

    public init(url: URL) {
        self = ["djvu", "djv"].contains(url.pathExtension.lowercased()) ? .djvu : .epub
    }
}

/// Shared reader selection and lifecycle for the app and the Quick Look panel.
@MainActor
public enum BookPreview {
    case epub(EPUBPreviewController)
    case djvu(DjVuPreviewController)

    public init(url: URL) {
        switch BookPreviewFormat(url: url) {
        case .epub: self = .epub(EPUBPreviewController())
        case .djvu: self = .djvu(DjVuPreviewController())
        }
    }

    public var controller: NSViewController {
        switch self {
        case .epub(let reader): return reader
        case .djvu(let reader): return reader
        }
    }

    public func open(_ url: URL, showsSidebar: Bool = true) {
        switch self {
        case .epub(let reader): reader.open(url, showsSidebar: showsSidebar)
        case .djvu(let reader): reader.open(url, showsSidebar: showsSidebar)
        }
    }

    public func stop() {
        switch self {
        case .epub(let reader): reader.stop()
        case .djvu(let reader): reader.stop()
        }
    }
}
