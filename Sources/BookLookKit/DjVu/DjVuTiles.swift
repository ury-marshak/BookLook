import AppKit

struct DjVuTileKey: Hashable {
    static let side = 512
    let page: Int
    let pixelsWide: Int
    let pixelsHigh: Int
    let x: Int
    let y: Int

    var width: Int { min(Self.side, pixelsWide - x) }
    var height: Int { min(Self.side, pixelsHigh - y) }
    var byteCount: Int { width * height * 3 }
    var request: DjVuDecoderClient.Tile {
        .init(pageWidth: pixelsWide, pageHeight: pixelsHigh, x: x, y: y, width: width, height: height)
    }

    func frame(in page: CGRect) -> CGRect {
        let sx = page.width / CGFloat(pixelsWide)
        let sy = page.height / CGFloat(pixelsHigh)
        return CGRect(x: page.minX + CGFloat(x) * sx, y: page.minY + CGFloat(y) * sy,
                      width: CGFloat(width) * sx, height: CGFloat(height) * sy)
    }

    static func visible(page: Int, frame: CGRect, viewport: CGRect, info: DjVuDecoderClient.PageInfo,
                        backingScale: CGFloat) -> [Self] {
        let rect = frame.intersection(viewport)
        guard !rect.isNull, !rect.isEmpty, frame.width > 0, frame.height > 0 else { return [] }
        // Keep an entire viewport of pixels within the retained-image budget
        // even on very large monitors. Never decode beyond the source detail.
        let pixelScale = min(backingScale, sqrt(2_000_000 / max(1, viewport.width * viewport.height)))
        let scale = min(1, pixelScale * frame.width / CGFloat(info.width),
                        CGFloat(DjVuRasterBatch.maximumTargetSide) / CGFloat(max(info.width, info.height)))
        let w = max(1, Int((CGFloat(info.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(info.height) * scale).rounded()))
        let sx = CGFloat(w) / frame.width
        let sy = CGFloat(h) / frame.height
        let x0 = max(0, Int((rect.minX - frame.minX) * sx) / side)
        let y0 = max(0, Int((rect.minY - frame.minY) * sy) / side)
        let x1 = min((w - 1) / side, Int((rect.maxX - frame.minX) * sx) / side)
        let y1 = min((h - 1) / side, Int((rect.maxY - frame.minY) * sy) / side)
        guard x0 <= x1, y0 <= y1 else { return [] }
        return (y0...y1).flatMap { y in (x0...x1).map { x in
            Self(page: page, pixelsWide: w, pixelsHigh: h, x: x * side, y: y * side)
        } }
    }
}

struct DjVuTileCache {
    static let budget = 16 * 1024 * 1024
    private(set) var byteCount = 0
    private var images: [DjVuTileKey: NSImage] = [:]
    private var order: [DjVuTileKey] = []

    func contains(_ key: DjVuTileKey) -> Bool { images[key] != nil }

    func tiles(for page: Int) -> [(DjVuTileKey, NSImage)] {
        order.filter { $0.page == page }.compactMap { key in images[key].map { (key, $0) } }
    }

    func canFit(_ keys: [DjVuTileKey], keeping visible: Set<DjVuTileKey>) -> Bool {
        let incoming = Set(keys)
        let protected = order.lazy.filter { visible.contains($0) && !incoming.contains($0) }
        return protected.reduce(0) { $0 + $1.byteCount } + keys.reduce(0) { $0 + $1.byteCount } <= Self.budget
    }

    mutating func reserve(_ keys: [DjVuTileKey], keeping visible: Set<DjVuTileKey>,
                          fallbackPages: ClosedRange<Int>) -> Bool {
        guard canFit(keys, keeping: visible) else { return false }
        for key in keys { remove(key) }
        let incoming = keys.reduce(0) { $0 + $1.byteCount }
        let dispensable = order.filter { !visible.contains($0) }
        let evictionOrder = dispensable.filter { !fallbackPages.contains($0.page) }
            + dispensable.filter { fallbackPages.contains($0.page) }
        for key in evictionOrder where byteCount + incoming > Self.budget { remove(key) }
        return true
    }

    // reserve() and commit() run synchronously on the main actor.
    mutating func commit(_ keys: [DjVuTileKey], images newImages: [NSImage]) {
        for (key, image) in zip(keys, newImages) {
            images[key] = image
            byteCount += key.byteCount
            order.append(key)
        }
    }

    mutating func evict(outside pages: ClosedRange<Int>) {
        for key in order where !pages.contains(key.page) { remove(key) }
    }

    mutating func remove(page: Int) {
        for key in order where key.page == page { remove(key) }
    }

    mutating func discardProvisional(for target: DjVuTileKey) {
        for key in order where key.page == target.page &&
            (key.pixelsWide != target.pixelsWide || key.pixelsHigh != target.pixelsHigh) { remove(key) }
    }

    private mutating func remove(_ key: DjVuTileKey) {
        if images.removeValue(forKey: key) != nil {
            order.removeAll { $0 == key }
            byteCount -= key.byteCount
        }
    }
}

func djVuRGBImage(_ bytes: Data, width: Int, height: Int) -> NSImage? {
    guard width > 0, height > 0, bytes.count == width * height * 3 else { return nil }
    // Do not keep the XPC reply's VM-backed NSData alive through the drawing cache.
    let pixels = bytes.withUnsafeBytes { CFDataCreate(nil, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    guard let pixels, let provider = CGDataProvider(data: pixels),
          let rgb = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                            bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true,
                            intent: .defaultIntent) else { return nil }
    let image = NSImage(cgImage: rgb, size: NSSize(width: width, height: height))
    image.cacheMode = .never
    return image
}
