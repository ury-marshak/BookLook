import Foundation

/// Private raster protocol. Count, info and text use the original fixed request.
struct DjVuRasterBatch {
    static let opcode: Int32 = 4
    static let version: Int32 = 1
    static let maximumPages = 4
    static let maximumTiles = 64
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumTileSide = 1024
    static let maximumTargetSide = 32_768
    private static let maximumWords = 5 + maximumPages * 4 + maximumTiles * 4

    struct Rectangle: Hashable {
        let x, y, width, height: Int
        var byteCount: Int { width * height * 3 } // only after validation
    }

    struct Page: Equatable {
        let index, width, height: Int
        let tiles: [Rectangle]
    }

    enum Test: Int32 { case lowBudget = 1, unexpectedExit, timeout, hold }

    let pages: [Page]
    let pixelBytes: Int
    let debugFault: Test?
    let debugPageSlot: Int

    init?(pages: [Page], debugFault: Test? = nil, debugPageSlot: Int = 0) {
        #if !DEBUG
        guard debugFault == nil else { return nil }
        #endif
        guard (1...Self.maximumPages).contains(pages.count),
              debugFault == nil ? debugPageSlot == 0 : pages.indices.contains(debugPageSlot) else { return nil }
        var indices = Set<Int>()
        var tileCount = 0
        var byteCount = 0
        for page in pages {
            guard Int32(exactly: page.index) != nil, page.index >= 0, indices.insert(page.index).inserted,
                  (1...Self.maximumTargetSide).contains(page.width),
                  (1...Self.maximumTargetSide).contains(page.height),
                  !page.tiles.isEmpty, page.tiles.count <= Self.maximumTiles - tileCount else { return nil }
            tileCount += page.tiles.count
            var seen = Set<Rectangle>()
            for tile in page.tiles {
                guard tile.x >= 0, tile.y >= 0, tile.x < page.width, tile.y < page.height,
                      (1...Self.maximumTileSide).contains(tile.width),
                      (1...Self.maximumTileSide).contains(tile.height),
                      tile.width <= page.width - tile.x, tile.height <= page.height - tile.y,
                      seen.insert(tile).inserted, tile.byteCount <= Self.maximumBytes - byteCount else { return nil }
                byteCount += tile.byteCount
            }
        }
        self.pages = pages
        self.pixelBytes = byteCount
        self.debugFault = debugFault
        self.debugPageSlot = debugPageSlot
    }

    init?(data: Data) {
        guard data.count.isMultiple(of: 4), (5...Self.maximumWords).contains(data.count / 4) else { return nil }
        let words = data.withUnsafeBytes { raw in
            (0..<(data.count / 4)).map { Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self))) }
        }
        guard words[0] == Int(Self.opcode), words[1] == Int(Self.version),
              (1...Self.maximumPages).contains(words[2]) else { return nil }
        let test = Test(rawValue: Int32(words[3]))
        guard words[3] == 0 || test != nil else { return nil }
        var pages: [Page] = []
        var cursor = 5
        for _ in 0..<words[2] {
            guard words.count - cursor >= 4 else { return nil }
            let n = words[cursor + 3]
            guard (1...Self.maximumTiles).contains(n), words.count - cursor - 4 >= n * 4 else { return nil }
            let tiles = (0..<n).map { ordinal in
                let i = cursor + 4 + 4 * ordinal
                return Rectangle(x: words[i], y: words[i + 1], width: words[i + 2], height: words[i + 3])
            }
            pages.append(Page(index: words[cursor], width: words[cursor + 1], height: words[cursor + 2], tiles: tiles))
            cursor += 4 + n * 4
        }
        guard cursor == words.count else { return nil }
        self.init(pages: pages, debugFault: test, debugPageSlot: words[4])
    }

    var words: [Int32] {
        var result = [Self.opcode, Self.version, Int32(pages.count), debugFault?.rawValue ?? 0, Int32(debugPageSlot)]
        for page in pages {
            result += [Int32(page.index), Int32(page.width), Int32(page.height), Int32(page.tiles.count)]
            for tile in page.tiles { result += [Int32(tile.x), Int32(tile.y), Int32(tile.width), Int32(tile.height)] }
        }
        return result
    }

    var data: Data { words.map(\.littleEndian).withUnsafeBytes { Data($0) } }
    var maximumReplyBytes: Int {
        pixelBytes + RasterFrames.headerBytes * (2 * pages.count + pages.reduce(0) { $0 + $1.tiles.count })
    }
}

/// A versioned stream of start, tile and terminal records with implicit, request-derived tile lengths.
/// Successful outcomes point into the validated reply buffer instead of retaining per-tile copies.
struct RasterFrames {
    enum Kind: Int32 { case start = 1, tile, terminal }
    struct Outcome {
        let page: Int
        let status: DjVuReplyStatus
        let tiles: [Range<Int>]
    }

    static let headerBytes = 16
    let batch: DjVuRasterBatch
    private(set) var outcomes: [Outcome] = []
    private(set) var activePage: Int?
    private(set) var completedBytes = 0
    var activeTileCount: Int { tiles.count }
    private var cursor = 0
    private var tiles: [Range<Int>] = []
    private var payload: Range<Int>?

    init(batch: DjVuRasterBatch) { self.batch = batch }

    mutating func consume(_ buffer: Data, supervisorReply: Bool = false,
                          pageIsAcknowledged: (Int) -> Bool = { _ in true },
                          onStart: (Int) -> Bool = { _ in true }) -> Bool {
        guard buffer.count <= batch.maximumReplyBytes else { return false }
        while true {
            if let payload {
                guard buffer.count >= payload.upperBound else { return true }
                tiles.append(payload)
                cursor = payload.upperBound
                self.payload = nil
            }
            guard cursor < buffer.count else { return true }
            guard outcomes.count < batch.pages.count, outcomes.last?.status != .timeout else { return false }
            guard buffer.count - cursor >= Self.headerBytes else { return true }
            let (version, kind, index, value) = buffer.withUnsafeBytes { raw in
                func word(_ i: Int) -> Int32 { Int32(littleEndian: raw.loadUnaligned(fromByteOffset: cursor + i * 4, as: Int32.self)) }
                return (word(0), Kind(rawValue: word(1)), Int(word(2)), word(3))
            }
            let page = batch.pages[outcomes.count]
            guard version == DjVuRasterBatch.version, index == page.index, let kind else { return false }
            cursor += Self.headerBytes
            switch kind {
            case .start:
                guard activePage == nil, value == 0 else { return false }
                activePage = index
                guard onStart(index) else { return false }
            case .tile:
                guard activePage == index, pageIsAcknowledged(index),
                      tiles.count < page.tiles.count, Int(value) == tiles.count else { return false }
                payload = cursor..<(cursor + page.tiles[tiles.count].byteCount)
            case .terminal:
                guard activePage == index, pageIsAcknowledged(index),
                      let status = DjVuReplyStatus(rawValue: value) else { return false }
                switch status {
                case .ok: guard tiles.count == page.tiles.count else { return false }
                case .unreadable, .unavailable, .timeout: break
                case .workerStopped, .overBudget:
                    guard supervisorReply, tiles.isEmpty, cursor == buffer.count else { return false }
                case .cancelled, .invalidRequest: return false
                }
                outcomes.append(.init(page: index, status: status, tiles: status == .ok ? tiles : []))
                activePage = nil
                tiles.removeAll(keepingCapacity: true)
                completedBytes = cursor
            }
        }
    }

    static func header(_ kind: Kind, page: Int, value: Int32 = 0) -> Data {
        [DjVuRasterBatch.version, kind.rawValue, Int32(page), value].map(\.littleEndian).withUnsafeBytes { Data($0) }
    }
}
