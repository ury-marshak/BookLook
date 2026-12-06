import CoreGraphics

/// A snapshot of display geometry in points, not backing pixels.
public struct QuickLookDisplayGeometry {
    let contentLimit: CGSize

    public init?(frame: CGRect, visibleFrame: CGRect) {
        guard [frame, visibleFrame].allSatisfy({ rect in
            !rect.isInfinite && [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                                 rect.maxX, rect.maxY].allSatisfy({ $0.isFinite })
                && rect.size.width > 0 && rect.size.height > 0
        }) else { return nil }
        let usable = frame.intersection(visibleFrame)
        let width = usable.width - 32
        let height = min(0.9 * frame.height, usable.height - 32) - 40
        guard !usable.isNull, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        contentLimit = CGSize(width: width, height: height)
    }

    /// Select the first usable estimate: preview window, key-window screen, or primary display.
    public static func preferred(window: Self?, main: Self?, primary: Self?) -> Self? {
        window ?? main ?? primary
    }
}

struct QuickLookArtworkFit {
    let sidebar: CGFloat
    let verticalChrome: CGFloat
    let minimumHorizontalPadding: CGFloat
    let horizontalPaddingFraction: CGFloat

    func contentSize(artwork: CGSize, limit: CGSize,
                     integralArtwork: Bool = false) -> CGSize? {
        let paneLimit = limit.width - sidebar
        let ratio = artwork.width / artwork.height
        let widthLimit = paneLimit - max(minimumHorizontalPadding, horizontalPaddingFraction * paneLimit)
        let heightLimit = limit.height - verticalChrome
        guard artwork.width.isFinite, artwork.height.isFinite, artwork.width > 0, artwork.height > 0,
              ratio.isFinite, ratio > 0, widthLimit > 0, heightLimit > 0 else { return nil }

        var width = min(widthLimit, heightLimit * ratio)
        if integralArtwork { width = width.rounded(.down) }
        let height = integralArtwork
            ? (width * (artwork.height / artwork.width)).rounded(.up)
            : min(heightLimit, width / ratio)
        guard width > 0, height > 0 else { return nil }
        // Invert width minus padding: padding can be a fixed amount or a fraction of the pane.
        let paneWidth = max(width + minimumHorizontalPadding, width / (1 - horizontalPaddingFraction))
        return CGSize(width: min(paneLimit, paneWidth) + sidebar, height: height + verticalChrome)
    }
}
