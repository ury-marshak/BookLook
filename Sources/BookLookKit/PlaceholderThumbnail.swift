import CoreGraphics
import CoreText
import Foundation

public enum PlaceholderThumbnail {
    // Draw directly in the destination context, using a normalized square for the book design.
    @discardableResult
    public static func draw(file: BookFile, in context: CGContext, size: CGSize) -> Bool {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return false
        }
        let side = min(size.width, size.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
        context.scaleBy(x: side / 192, y: side / 192)
        context.textMatrix = .identity
        context.setFillColor(CGColor(srgbRed: 0.08, green: 0.25, blue: 0.28, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
        context.setFillColor(CGColor(srgbRed: 0.34, green: 0.83, blue: 0.71, alpha: 1))
        context.fill(CGRect(x: 14, y: 16, width: 8, height: 160))

        drawText("BookLook works", pointSize: 15, in: CGRect(x: 32, y: 143, width: 148, height: 30), context: context)
        drawText(file.name, pointSize: 12, minimumPointSize: 6,
                 in: CGRect(x: 32, y: 40, width: 148, height: 97), context: context)
        drawText(file.formattedSize, pointSize: 10, in: CGRect(x: 32, y: 14, width: 148, height: 22), context: context)
        return true
    }

    private static func drawText(_ string: String, pointSize: Int, minimumPointSize: Int? = nil,
                                 in rect: CGRect, context: CGContext) {
        let path = CGPath(rect: rect, transform: nil)
        let floor = minimumPointSize ?? pointSize
        for size in (floor...pointSize).reversed() {
            let text = NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, CGFloat(size), nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ])
            let framesetter = CTFramesetterCreateWithAttributedString(text)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            if size == floor || CTFrameGetVisibleStringRange(frame).length == text.length {
                CTFrameDraw(frame, context)
                return
            }
        }
    }
}
