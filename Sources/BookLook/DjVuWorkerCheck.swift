#if DEBUG
import BookLookKit
import Foundation

/// A signed integration check; XCTest runs separately and must not re-sign the service used here.
enum DjVuWorkerCheck {
    struct CheckError: LocalizedError { let errorDescription: String? }

    static func run(_ url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        let client = DjVuDecoderClient()
        let first = try count(client, file)
        let second = try count(client, file)
        guard first.count == second.count, first.workerPID != second.workerPID else {
            throw CheckError(errorDescription: "DjVu worker check did not produce two matching counts from distinct workers.")
        }
        print("pages=\(first.count) reaped-workers=\(first.workerPID),\(second.workerPID)")
    }

    static func lifecycle(_ url: URL, truncated truncatedURL: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        let broken = try FileHandle(forReadingFrom: truncatedURL)
        let tile = DjVuDecoderClient.Tile(pageWidth: 240, pageHeight: 320, x: 0, y: 0, width: 240, height: 320)
        let client = DjVuDecoderClient()
        let info: DjVuDecoderClient.PageInfo = try call { client.pageInfo(file, index: 0, completion: $0) }
        guard info.width > 0, info.height > 0 else { throw CheckError(errorDescription: "Invalid page geometry.") }
        let good: Data = try call { client.render(file, index: 0, tile: tile, completion: $0) }
        guard good.count == tile.width * tile.height * 3, Set(good).count > 1 else {
            throw CheckError(errorDescription: "Missing pixels from the signed worker.")
        }
        let invalid = DjVuDecoderClient.Tile(pageWidth: Int.max, pageHeight: 320, x: 0, y: 0, width: 240, height: 320)
        try expect(.invalidRequest) { let _: Data = try call { client.render(file, index: 0, tile: invalid, completion: $0) } }
        try expect(.unreadable) { _ = try count(client, broken) }

        // The JPEG-layer fixture keeps a worker busy long enough to cancel a live render.
        let cancelled = ResultBox<Data>()
        let id = client.render(file, index: 0, tile: tile, completion: cancelled.finish)
        usleep(20_000)
        client.cancel(id)
        try expect(.cancelled) { _ = try cancelled.wait() }
        guard try count(client, file).count > 0 else { throw CheckError(errorDescription: "Could not reuse the live connection.") }

        // Dispose a connection while a render is pending. Only the new generation
        // can deliver content, even if an old callback arrives after close().
        for _ in 0..<3 {
            let old = DjVuDecoderClient()
            let late = ResultBox<Data>()
            old.render(file, index: 0, tile: tile, completion: late.finish)
            usleep(20_000)
            old.close()
            let replacement = DjVuDecoderClient()
            _ = try count(replacement, file)
            switch Result(catching: { try late.wait() }) {
            case .success:
                throw CheckError(errorDescription: "Render finished before closure; use the large JPEG-layer fixture.")
            case .failure(let error) where error is CheckError:
                throw error
            case .failure: break
            }
        }
        print("PASS: bounded render, invalid dimensions, truncated input, cancellation, and replacement")
    }

    static func memory(_ url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        let client = DjVuDecoderClient()
        let tile = DjVuDecoderClient.Tile(pageWidth: 240, pageHeight: 320, x: 0, y: 0, width: 240, height: 320)
        guard try count(client, file).count == 2 else {
            throw CheckError(errorDescription: "Expected a two-page budget fixture.")
        }
        let first: Data = try call { client.render(file, index: 0, tile: tile, completion: $0) }
        try expect(.overBudget) {
            let _: Data = try call { client.testWorker(file, tile: tile, exceedsBudget: true, completion: $0) }
        }
        let second: Data = try call { client.render(file, index: 1, tile: tile, completion: $0) }
        try expect(.workerStopped) {
            let _: Data = try call { client.testWorker(file, tile: tile, exceedsBudget: false, completion: $0) }
        }
        let recovered: Data = try call { client.render(file, index: 1, tile: tile, completion: $0) }
        guard first != second, second == recovered, Set(first).count > 1, Set(second).count > 1 else {
            throw CheckError(errorDescription: "Expected distinct pages and a stable recovered image.")
        }
        print("PASS: large JPEG render, memory stop, same-session page recovery, unknown worker death")
    }

    private static func expect(_ expected: DjVuDecoderClient.Failure, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw CheckError(errorDescription: "Expected DjVu decoder failure: \(expected)")
        } catch let failure as DjVuDecoderClient.Failure where failure == expected { }
    }

    private static func count(_ client: DjVuDecoderClient, _ file: FileHandle) throws -> DjVuDecoderClient.PageCount {
        try call { client.pageCount(file, completion: $0) }
    }

    private static func call<Value>(_ action: (@escaping (Result<Value, Error>) -> Void) -> Void) throws -> Value {
        let box = ResultBox<Value>()
        action(box.finish)
        return try box.wait()
    }

    private final class ResultBox<Value> {
        let ready = DispatchSemaphore(value: 0)
        var result: Result<Value, Error>?
        func finish(_ result: Result<Value, Error>) {
            self.result = result
            ready.signal()
        }
        func wait() throws -> Value {
            guard ready.wait(timeout: .now() + .seconds(20)) == .success, let result else {
                throw CheckError(errorDescription: "DjVu XPC reply timed out.")
            }
            return try result.get()
        }
    }
}
#endif
