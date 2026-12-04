import Foundation

/// Reserve space for every page using an average scan shape, then refine only
/// the pages reached by the reader. A sparse Fenwick tree stores corrections.
struct DjVuPageLayout {
    struct Anchor: Equatable {
        let index: Int
        let fraction: CGFloat
    }

    static let margin: CGFloat = 16
    static let gap: CGFloat = 12
    static let estimatedRatio: CGFloat = 1.36
    let count: Int
    private(set) var info: [Int: DjVuDecoderClient.PageInfo] = [:]
    private var differences: [Int: CGFloat] = [:]

    init(count: Int) { self.count = count }

    mutating func measure(_ page: Int, _ value: DjVuDecoderClient.PageInfo) {
        guard (0..<count).contains(page) else { return }
        let oldRatio = ratio(page)
        info[page] = value
        let delta = ratio(page) - oldRatio
        guard delta != 0 else { return }
        var slot = page + 1
        while slot <= count {
            differences[slot, default: 0] += delta
            slot += slot & -slot
        }
    }

    private func ratio(_ page: Int) -> CGFloat {
        // ddjvu_document_get_pageinfo already exchanges axes for odd rotations.
        guard let info = info[page] else { return Self.estimatedRatio }
        return CGFloat(max(1, info.height)) / CGFloat(max(1, info.width))
    }

    func top(_ page: Int, width: CGFloat) -> CGFloat {
        var correction: CGFloat = 0
        var slot = page
        while slot > 0 {
            correction += differences[slot, default: 0]
            slot -= slot & -slot
        }
        return Self.margin + CGFloat(page) * Self.gap + (CGFloat(page) * Self.estimatedRatio + correction) * width
    }

    func frame(_ page: Int, width: CGFloat, documentWidth: CGFloat) -> CGRect {
        CGRect(x: (documentWidth - width) / 2, y: top(page, width: width),
               width: width, height: ratio(page) * width)
    }

    func height(width: CGFloat) -> CGFloat {
        count == 0 ? 0 : top(count, width: width) - Self.gap + Self.margin
    }

    func page(at y: CGFloat, width: CGFloat) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if top(middle, width: width) <= y { low = middle + 1 }
            else { high = middle }
        }
        return max(0, low - 1)
    }

    func anchor(at y: CGFloat, width: CGFloat) -> Anchor {
        let page = page(at: y, width: width)
        let top = top(page, width: width)
        let height = max(1, self.top(page + 1, width: width) - top)
        return Anchor(index: page, fraction: (y - top) / height)
    }

    func offset(for anchor: Anchor, width: CGFloat) -> CGFloat {
        let top = top(anchor.index, width: width)
        let height = max(1, self.top(anchor.index + 1, width: width) - top)
        return top + height * anchor.fraction
    }
}
