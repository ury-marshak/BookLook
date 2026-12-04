import Foundation

struct DjVuRequest {
    // The standalone metadata/text commands keep their fixed eight-word format.
    enum Kind: Int32 { case count = 0, pageInfo = 1, text = 3 }

    let kind: Kind
    let page: Int32

    init?(kind: Kind, page: Int) {
        guard let page = Int32(exactly: page), page >= 0, kind != .count || page == 0 else { return nil }
        self.kind = kind
        self.page = page
    }

    init?(data: Data) {
        guard data.count == 32 else { return nil }
        let words = data.withUnsafeBytes { raw in
            (0..<8).map { Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self)) }
        }
        guard let kind = Kind(rawValue: words[0]), words[2...].allSatisfy({ $0 == 0 }) else { return nil }
        self.init(kind: kind, page: Int(words[1]))
    }

    var words: [Int32] { [kind.rawValue, page, 0, 0, 0, 0, 0, 0] }
    var data: Data { words.map(\.littleEndian).withUnsafeBytes { Data($0) } }

    func acceptsResponse(bytes: Int) -> Bool {
        kind == .text ? (0...responseBytes).contains(bytes) : bytes == responseBytes
    }

    var responseBytes: Int {
        switch kind {
        case .count: return 4
        case .pageInfo: return 16
        case .text: return 128 * 1024
        }
    }
}

enum DjVuReplyStatus: Int32 {
    // The first four are also the worker's reply codes.
    case ok = 0, unreadable = 1, unavailable = 2, timeout = 3
    case cancelled = 4, invalidRequest = 5, workerStopped = 6
    case overBudget = 7
}
