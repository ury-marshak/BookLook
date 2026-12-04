import Foundation

struct DjVuRequest {
    // Eight little-endian Int32s on the wire. The worker receives the validated
    // fields as numeric arguments, never as document paths.
    enum Kind: Int32 { case count = 0, pageInfo = 1, tile = 2, text = 3 }
    static let maximumTileSide: Int32 = 1024
    static let maximumTargetSide: Int32 = 32_768

    let kind: Kind
    let page: Int32
    let geometry: [Int32]
    #if DEBUG
    enum Test: Int32 { case lowBudget = 1, unexpectedExit = 2 }
    var test: Test?
    #endif

    init?(kind: Kind, page: Int, geometry: [Int]) {
        guard let page = Int32(exactly: page), page >= 0, geometry.count == 6 else { return nil }
        let fields = geometry.compactMap(Int32.init(exactly:))
        guard fields.count == 6 else { return nil }
        if kind == .tile {
            let (pw, ph, x, y, w, h) = (fields[0], fields[1], fields[2], fields[3], fields[4], fields[5])
            guard pw > 0, ph > 0, pw <= Self.maximumTargetSide, ph <= Self.maximumTargetSide,
                  x >= 0, y >= 0, x < pw, y < ph, w > 0, h > 0, w <= pw - x, h <= ph - y,
                  w <= Self.maximumTileSide, h <= Self.maximumTileSide else { return nil }
        } else {
            guard fields.allSatisfy({ $0 == 0 }), kind != .count || page == 0 else { return nil }
        }
        self.kind = kind
        self.page = page
        self.geometry = fields
    }

    init?(data: Data) {
        #if DEBUG
        guard data.count == 32 || data.count == 36 else { return nil }
        #else
        guard data.count == 32 else { return nil }
        #endif
        let fields = data.withUnsafeBytes { raw in
            (0..<8).map { Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self))) }
        }
        guard let kind = Kind(rawValue: Int32(fields[0])) else { return nil }
        self.init(kind: kind, page: fields[1], geometry: Array(fields[2...]))
        #if DEBUG
        if data.count == 36 {
            guard kind == .tile, let test = data.withUnsafeBytes({
                Test(rawValue: Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 32, as: Int32.self)))
            }) else { return nil }
            self.test = test
        }
        #endif
    }

    var words: [Int32] { [kind.rawValue, page] + geometry }
    var data: Data {
        var encoded = words
        #if DEBUG
        if let test { encoded.append(test.rawValue) }
        #endif
        return encoded.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    func acceptsResponse(bytes: Int) -> Bool {
        kind == .text ? (0...responseBytes).contains(bytes) : bytes == responseBytes
    }

    var responseBytes: Int {
        switch kind {
        case .count: return 4
        case .pageInfo: return 16
        case .tile: return Int(geometry[4]) * Int(geometry[5]) * 3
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
