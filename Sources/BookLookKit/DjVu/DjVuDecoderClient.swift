import Foundation

public final class DjVuDecoderClient {
    public struct PageCount {
        public let count: Int
        public let workerPID: Int32
    }

    public struct PageInfo {
        public let width: Int
        public let height: Int
        public let dpi: Int
        public let rotation: Int
    }

    public struct Tile: Equatable {
        public let pageWidth: Int
        public let pageHeight: Int
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int

        public init(pageWidth: Int, pageHeight: Int, x: Int, y: Int, width: Int, height: Int) {
            self.pageWidth = pageWidth
            self.pageHeight = pageHeight
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public struct PageRender {
        public let index: Int
        public let tiles: [Tile]

        public init(index: Int, tiles: [Tile]) {
            self.index = index
            self.tiles = tiles
        }

        fileprivate var job: DjVuRasterBatch.Page? {
            guard let first = tiles.first, tiles.count <= DjVuRasterBatch.maximumTiles,
                  tiles.allSatisfy({ $0.pageWidth == first.pageWidth && $0.pageHeight == first.pageHeight })
            else { return nil }
            return .init(index: index, width: first.pageWidth, height: first.pageHeight, tiles: tiles.map {
                .init(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            })
        }
    }

    public struct RasterReply {
        public struct Page {
            public let index: Int
            public let failure: Failure?
            fileprivate let tiles: [Range<Int>]
            public var tileCount: Int { tiles.count }
        }

        public let pages: [Page]
        public let workerPID: Int32
        /// A process-level failure can coexist with otherwise usable page outcomes.
        public let failure: Failure?
        fileprivate let data: Data

        public func pixels(page index: Int, tile ordinal: Int) -> Data? {
            guard let page = pages.first(where: { $0.index == index }), page.tiles.indices.contains(ordinal) else { return nil }
            let range = page.tiles[ordinal]
            return data[(data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)]
        }
    }

    public enum Failure: LocalizedError {
        case unreadable, unavailable, timeout, cancelled, invalidRequest, workerStopped, overBudget

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "Couldn't read the DjVu content."
            case .unavailable: return "This page requires data outside the selected DjVu file."
            case .timeout: return "The DjVu decoder timed out."
            case .cancelled: return "The DjVu request was cancelled."
            case .invalidRequest: return "Invalid DjVu decoder request."
            case .workerStopped: return "Couldn't render this page."
            case .overBudget: return "Page too big — this page needs more memory to render."
            }
        }

        fileprivate init(_ status: DjVuReplyStatus?) {
            switch status {
            case .unreadable: self = .unreadable
            case .unavailable: self = .unavailable
            case .timeout: self = .timeout
            case .cancelled: self = .cancelled
            case .invalidRequest: self = .invalidRequest
            case .overBudget: self = .overBudget
            default: self = .workerStopped
            }
        }
    }

    private let connection: NSXPCConnection

    public init() {
        connection = NSXPCConnection(serviceName: djVuServiceName)
        connection.remoteObjectInterface = NSXPCInterface(with: DjVuServiceProtocol.self)
        connection.resume()
    }

    private final class SessionState {
        private let lock = NSLock()
        private var closed = false
        private var requests: [UUID: Bool] = [:]

        func begin(_ id: UUID) -> Bool {
            lock.withLock {
                guard !closed else { return false }
                requests[id] = false
                return true
            }
        }

        func cancel(_ id: UUID) -> Bool {
            lock.withLock {
                guard requests[id] == false else { return false }
                requests[id] = true
                return true
            }
        }

        // Atomically select one completion and decide whether cancellation won.
        func finish(_ id: UUID) -> Bool? {
            lock.withLock { requests.removeValue(forKey: id).map { $0 || closed } }
        }

        func close() { lock.withLock { closed = true } }
    }
    private let state = SessionState()

    deinit { connection.invalidate() }

    /// Invalidate the session when changing documents. Callers should still
    /// guard presentation with their document and layout generation.
    public func close() {
        state.close()
        connection.invalidate()
    }

    public func cancel(_ id: UUID) {
        guard state.cancel(id) else { return }
        let service = connection.remoteObjectProxyWithErrorHandler { _ in } as? DjVuServiceProtocol
        service?.cancel(id)
    }

    @discardableResult
    public func pageCount(_ file: FileHandle, completion: @escaping (Result<PageCount, Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .count, page: 0)
        return send(request, file: file, completion: completion) { data, pid in
            let count = data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
            guard count > 0 else { throw Failure.workerStopped }
            return PageCount(count: Int(count), workerPID: pid)
        }
    }

    @discardableResult
    public func pageInfo(_ file: FileHandle, index: Int,
                         completion: @escaping (Result<PageInfo, Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .pageInfo, page: index)
        return send(request, file: file, completion: completion) { data, _ in
            let words = data.withUnsafeBytes { raw in
                (0..<4).map { Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self))) }
            }
            guard words[0] > 0, words[1] > 0, (0...3).contains(words[3]) else { throw Failure.unreadable }
            return PageInfo(width: words[0], height: words[1], dpi: words[2], rotation: words[3])
        }
    }

    @discardableResult
    func text(_ file: FileHandle, index: Int, completion: @escaping (Result<[DjVuTextRun], Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .text, page: index)
        return send(request, file: file, completion: completion) { data, _ in try DjVuTextRun.decode(data) }
    }

    /// Top-left, packed RGB. The reply contains only completed page outcomes.
    @discardableResult
    public func render(_ file: FileHandle, pages: [PageRender],
                       completion: @escaping (Result<RasterReply, Error>) -> Void) -> UUID {
        render(file, pages: pages, fault: nil, slot: 0, completion: completion)
    }

    @discardableResult
    public func render(_ file: FileHandle, index: Int, tile: Tile,
                       completion: @escaping (Result<Data, Error>) -> Void) -> UUID {
        render(file, pages: [.init(index: index, tiles: [tile])]) { result in
            completion(result.flatMap { reply in Result { try Self.singleTile(reply, index: index) } })
        }
    }

    private static func singleTile(_ reply: RasterReply, index: Int) throws -> Data {
        if let error = reply.pages.first?.failure ?? reply.failure { throw error }
        guard let pixels = reply.pixels(page: index, tile: 0) else { throw Failure.workerStopped }
        return pixels
    }

    #if DEBUG
    public enum RasterTest { case budget, crash, timeout, hold }

    @discardableResult
    public func testRaster(_ file: FileHandle, pages: [PageRender], fault: RasterTest, slot: Int,
                           completion: @escaping (Result<RasterReply, Error>) -> Void) -> UUID {
        let mode: DjVuRasterBatch.Test
        switch fault {
        case .budget: mode = .lowBudget
        case .crash: mode = .unexpectedExit
        case .timeout: mode = .timeout
        case .hold: mode = .hold
        }
        return render(file, pages: pages, fault: mode, slot: slot, completion: completion)
    }

    @discardableResult
    public func testWorker(_ file: FileHandle, index: Int = 0, tile: Tile, exceedsBudget: Bool,
                           completion: @escaping (Result<Data, Error>) -> Void) -> UUID {
        testRaster(file, pages: [.init(index: index, tiles: [tile])], fault: exceedsBudget ? .budget : .crash, slot: 0) { result in
            completion(result.flatMap { reply in Result { try Self.singleTile(reply, index: index) } })
        }
    }
    #endif

    private func render(_ file: FileHandle, pages: [PageRender], fault: DjVuRasterBatch.Test?, slot: Int,
                        completion: @escaping (Result<RasterReply, Error>) -> Void) -> UUID {
        let jobs = pages.count <= DjVuRasterBatch.maximumPages ? pages.compactMap(\.job) : []
        let batch = jobs.count == pages.count ? DjVuRasterBatch(pages: jobs, debugFault: fault, debugPageSlot: slot) : nil
        return send(batch?.data, file: file, completion: completion) { status, data, pid in
            guard let batch, pid > 0, !data.isEmpty else { throw Failure(status) }
            guard status == .ok || status == .workerStopped || status == .timeout || status == .overBudget else {
                throw Failure(status)
            }
            var parser = RasterFrames(batch: batch)
            guard parser.consume(data, supervisorReply: true), parser.completedBytes == data.count,
                  status != .ok || parser.outcomes.count == batch.pages.count,
                  parser.outcomes.allSatisfy({ outcome in
                      switch outcome.status {
                      case .overBudget, .workerStopped: return outcome.status == status
                      default: return true
                      }
                  }), status != .overBudget || parser.outcomes.last?.status == .overBudget
            else { throw Failure.workerStopped }
            return RasterReply(pages: parser.outcomes.map {
                .init(index: $0.page, failure: $0.status == .ok ? nil : Failure($0.status), tiles: $0.tiles)
            }, workerPID: pid, failure: status == .ok ? nil : Failure(status), data: data)
        }
    }

    private func send<Value>(_ request: DjVuRequest?, file: FileHandle,
                             completion: @escaping (Result<Value, Error>) -> Void,
                             parse: @escaping (Data, Int32) throws -> Value) -> UUID {
        send(request?.data, file: file, completion: completion) { status, data, pid in
            guard status == .ok else { throw Failure(status) }
            guard request?.acceptsResponse(bytes: data.count) == true, pid > 0 else { throw Failure.workerStopped }
            return try parse(data, pid)
        }
    }

    private func send<Value>(_ request: Data?, file: FileHandle,
                             completion: @escaping (Result<Value, Error>) -> Void,
                             parse: @escaping (DjVuReplyStatus?, Data, Int32) throws -> Value) -> UUID {
        let id = UUID()
        guard let request else {
            completion(.failure(Failure.invalidRequest))
            return id
        }
        let state = self.state
        guard state.begin(id) else {
            completion(.failure(Failure.cancelled))
            return id
        }
        func finish(_ result: () -> Result<Value, Error>) {
            guard let wasCancelled = state.finish(id) else { return }
            completion(wasCancelled ? .failure(Failure.cancelled) : result())
        }
        guard let service = connection.remoteObjectProxyWithErrorHandler({ error in finish { .failure(error) } })
            as? DjVuServiceProtocol else {
            finish { .failure(Failure.workerStopped) }
            return id
        }
        service.decode(file, id: id, request: request) { code, data, pid in
            finish { Result { try parse(DjVuReplyStatus(rawValue: code), data, pid) } }
        }
        return id
    }
}
