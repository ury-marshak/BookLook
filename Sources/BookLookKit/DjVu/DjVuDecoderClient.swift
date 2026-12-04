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
        var isClosed: Bool { lock.withLock { closed } }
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
        let service = connection.remoteObjectProxyWithErrorHandler { _ in } as? DjVuServiceProtocol
        service?.cancel(id)
    }

    @discardableResult
    public func pageCount(_ file: FileHandle, completion: @escaping (Result<PageCount, Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .count, page: 0, geometry: [0, 0, 0, 0, 0, 0])
        return send(request, file: file, completion: completion) { data, pid in
            let count = data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
            guard count > 0 else { throw Failure.workerStopped }
            return PageCount(count: Int(count), workerPID: pid)
        }
    }

    @discardableResult
    public func pageInfo(_ file: FileHandle, index: Int,
                         completion: @escaping (Result<PageInfo, Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .pageInfo, page: index, geometry: [0, 0, 0, 0, 0, 0])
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
        let request = DjVuRequest(kind: .text, page: index, geometry: [0, 0, 0, 0, 0, 0])
        return send(request, file: file, completion: completion) { data, _ in try DjVuTextRun.decode(data) }
    }

    /// Top-left, packed RGB. The caller owns the returned tile and its eviction.
    @discardableResult
    public func render(_ file: FileHandle, index: Int, tile: Tile,
                       completion: @escaping (Result<Data, Error>) -> Void) -> UUID {
        let request = DjVuRequest(kind: .tile, page: index,
                                  geometry: [tile.pageWidth, tile.pageHeight, tile.x, tile.y, tile.width, tile.height])
        return send(request, file: file, completion: completion) { data, _ in data }
    }

    #if DEBUG
    @discardableResult
    public func testWorker(_ file: FileHandle, index: Int = 0, tile: Tile, exceedsBudget: Bool,
                           completion: @escaping (Result<Data, Error>) -> Void) -> UUID {
        var request = DjVuRequest(kind: .tile, page: index,
                                  geometry: [tile.pageWidth, tile.pageHeight, tile.x, tile.y, tile.width, tile.height])
        request?.test = exceedsBudget ? .lowBudget : .unexpectedExit
        return send(request, file: file, completion: completion) { data, _ in data }
    }
    #endif

    private func send<Value>(_ request: DjVuRequest?, file: FileHandle,
                             completion: @escaping (Result<Value, Error>) -> Void,
                             parse: @escaping (Data, Int32) throws -> Value) -> UUID {
        let id = UUID()
        guard !state.isClosed else {
            completion(.failure(Failure.cancelled))
            return id
        }
        guard let request else {
            completion(.failure(Failure.invalidRequest))
            return id
        }
        guard let service = connection.remoteObjectProxyWithErrorHandler({ completion(.failure($0)) })
            as? DjVuServiceProtocol else {
            completion(.failure(Failure.workerStopped))
            return id
        }
        service.decode(file, id: id, request: request.data) { [state] code, data, pid in
            guard !state.isClosed else {
                completion(.failure(Failure.cancelled))
                return
            }
            let status = DjVuReplyStatus(rawValue: code)
            guard status == .ok else {
                completion(.failure(Failure(status)))
                return
            }
            guard request.acceptsResponse(bytes: data.count), pid > 0 else {
                completion(.failure(Failure.workerStopped))
                return
            }
            completion(Result { try parse(data, pid) })
        }
        return id
    }
}
