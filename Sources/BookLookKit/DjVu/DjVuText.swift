import AppKit

struct DjVuTextRun {
    let box: CGRect
    let text: String
    let startsLine: Bool

    static func decode(_ bytes: Data) throws -> [Self] {
        let runs = bytes.withUnsafeBytes { raw -> [Self]? in
            var result: [Self] = []
            var offset = 0
            while offset < raw.count {
                guard raw.count - offset >= 24, result.count < 4096 else { return nil }
                func word(_ i: Int) -> Int {
                    Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + i * 4, as: Int32.self)))
                }
                let (x, y, right, top, separator, size) = (word(0), word(1), word(2), word(3), word(4), word(5))
                offset += 24
                guard x < right, y < top, separator == 0 || separator == 1,
                      size > 0, size <= raw.count - offset,
                      let text = String(bytes: raw[offset..<(offset + size)], encoding: .utf8) else { return nil }
                result.append(Self(box: CGRect(x: x, y: y, width: right - x, height: top - y),
                                   text: text, startsLine: separator == 1))
                offset += size
            }
            return result
        }
        guard let runs else { throw DjVuDecoderClient.Failure.unreadable }
        return runs
    }

    func frame(in page: CGRect, info: DjVuDecoderClient.PageInfo) -> CGRect {
        let width = CGFloat(info.width)
        let height = CGFloat(info.height)
        let rotated: CGRect
        // DjVu metadata is already rotated; the text rectangles are not.
        switch info.rotation {
        case 1: rotated = CGRect(x: width - box.maxY, y: height - box.maxX, width: box.height, height: box.width)
        case 2: rotated = CGRect(x: width - box.maxX, y: box.minY, width: box.width, height: box.height)
        case 3: rotated = CGRect(x: box.minY, y: box.minX, width: box.height, height: box.width)
        default: rotated = CGRect(x: box.minX, y: height - box.maxY, width: box.width, height: box.height)
        }
        let visible = rotated.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !visible.isNull else { return .null }
        return CGRect(x: page.minX + visible.minX * page.width / width,
                      y: page.minY + visible.minY * page.height / height,
                      width: visible.width * page.width / width, height: visible.height * page.height / height)
    }
}
