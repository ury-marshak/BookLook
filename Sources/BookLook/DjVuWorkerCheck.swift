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

    static func batch(_ url: URL, indirect indirectURL: URL) throws {
        typealias Decoder = DjVuDecoderClient
        let file = try FileHandle(forReadingFrom: url)
        let indirectFile = try FileHandle(forReadingFrom: indirectURL)
        let client = Decoder()
        defer { client.close() }

        func check(_ condition: Bool, _ message: String) throws {
            guard condition else { throw CheckError(errorDescription: "DjVu batch: \(message)") }
        }

        // The fixture script consumes these PID markers while the host is still running.
        func mark(_ label: String, _ pid: Int32) {
            FileHandle.standardOutput.write(Data("batch-check \(label) \(pid)\n".utf8))
        }

        let info: Decoder.PageInfo = try call { client.pageInfo(file, index: 0, completion: $0) }
        try check(info.rotation == 1 && info.width == 96 && info.height == 160, "expected a rotated first page")
        let regular = Decoder.Tile(pageWidth: 160, pageHeight: 96, x: 24, y: 16, width: 32, height: 32)
        let upper = Decoder.Tile(pageWidth: 96, pageHeight: 160, x: 8, y: 12, width: 32, height: 32)
        let lower = Decoder.Tile(pageWidth: 96, pageHeight: 160, x: 56, y: 112, width: 32, height: 32)
        let first = Decoder.PageRender(index: 3, tiles: [regular])
        let middle = Decoder.PageRender(index: 0, tiles: [upper, lower])
        let last = Decoder.PageRender(index: 2, tiles: [regular])
        let pages = [first, middle, last]

        func render(_ jobs: [Decoder.PageRender], on input: FileHandle) throws -> Decoder.RasterReply {
            try call { client.render(input, pages: jobs, completion: $0) }
        }

        func outcomes(_ reply: Decoder.RasterReply, _ label: String, process: Decoder.Failure? = nil,
                      _ expected: [(Int, Decoder.Failure?, Int)]) throws {
            try check(reply.workerPID > 0 && reply.failure == process && reply.pages.count == expected.count,
                      "\(label): wrong PID, process failure, or outcome count")
            for (page, (index, failure, tiles)) in zip(reply.pages, expected) {
                try check(page.index == index && page.failure == failure && page.tileCount == tiles,
                          "\(label): wrong outcome for page \(index)")
                try check(reply.pixels(page: index, tile: tiles) == nil, "\(label): extra pixels for page \(index)")
            }
            mark(label, reply.workerPID)
        }

        func pixels(_ reply: Decoder.RasterReply, _ index: Int, _ ordinal: Int, _ tile: Decoder.Tile) throws -> Data {
            guard let bytes = reply.pixels(page: index, tile: ordinal), bytes.count == tile.width * tile.height * 3 else {
                throw CheckError(errorDescription: "DjVu batch: missing or wrong-sized tile \(ordinal) on page \(index)")
            }
            return bytes
        }

        var reference = [Int: [Data]]()
        for job in pages {
            var tiles = [Data]()
            for (ordinal, tile) in job.tiles.enumerated() {
                let singleton = [Decoder.PageRender(index: job.index, tiles: [tile])]
                let label = "ref-\(job.index)-\(ordinal)"
                let a = try render(singleton, on: file)
                let b = try render(singleton, on: file)
                try outcomes(a, label + "-a", [(job.index, nil, 1)])
                try outcomes(b, label + "-b", [(job.index, nil, 1)])
                let bytes = try pixels(a, job.index, 0, tile)
                let varied = stride(from: 3, to: bytes.count, by: 3).contains { offset in
                    let start = bytes.startIndex + offset
                    return !bytes[start..<(start + 3)].elementsEqual(bytes.prefix(3))
                }
                try check(try pixels(b, job.index, 0, tile) == bytes && varied, "\(label): unstable or flat reference")
                tiles.append(bytes)
            }
            reference[job.index] = tiles
        }
        let allTiles = pages.flatMap { reference[$0.index] ?? [] }
        try check(Set(allTiles).count == 4, "reference pages and rotated tiles must all differ")

        func compare(_ reply: Decoder.RasterReply, _ job: Decoder.PageRender, _ label: String) throws {
            for (ordinal, tile) in job.tiles.enumerated() {
                try check(try pixels(reply, job.index, ordinal, tile) == reference[job.index]?[ordinal],
                          "\(label): wrong pixels for page \(job.index), tile \(ordinal)")
            }
        }

        let good = try render(pages, on: file)
        try outcomes(good, "ordered", [(3, nil, 1), (0, nil, 2), (2, nil, 1)])
        for job in pages { try compare(good, job, "ordered") }

        let badIndex = Decoder.PageRender(index: 99, tiles: middle.tiles)
        let mixed = try render([first, badIndex, last], on: file)
        try outcomes(mixed, "unreadable", [(3, nil, 1), (99, .unreadable, 0), (2, nil, 1)])
        try compare(mixed, first, "unreadable")
        try compare(mixed, last, "unreadable")
        let unavailable = try render(pages, on: indirectFile)
        try outcomes(unavailable, "indirect", [(3, .unavailable, 0), (0, .unavailable, 0), (2, .unavailable, 0)])

        func recover(_ label: String, after failedPID: Int32, from reply: Decoder.RasterReply) throws {
            try outcomes(reply, label, [(2, nil, 1)])
            try check(reply.workerPID != failedPID, "\(label): reused failed worker")
            try compare(reply, last, label)
        }

        let faults: [(String, Decoder.RasterTest, Decoder.Failure)] = [
            ("crash", .crash, .workerStopped), ("budget", .budget, .overBudget), ("timeout", .timeout, .timeout)
        ]
        var priorPID = unavailable.workerPID
        for (label, fault, failure) in faults {
            let failed: Decoder.RasterReply = try call { client.testRaster(file, pages: pages, fault: fault, slot: 1, completion: $0) }
            try outcomes(failed, label, process: failure, [(3, nil, 1), (0, failure, 0)])
            try compare(failed, first, label)
            try check(failed.pixels(page: 0, tile: 1) == nil && failed.pixels(page: 2, tile: 0) == nil,
                      "\(label): exposed an interrupted or unattempted tile")
            let recovered = try render([last], on: file)
            try recover(label + "-recovery", after: failed.workerPID, from: recovered)
            priorPID = recovered.workerPID
        }

        // The runner releases this gate only after observing the held second page of
        // the next worker from this supervisor. Never cancel after an arbitrary delay.
        let gate = url.deletingLastPathComponent().appendingPathComponent("batch-hold-ready")
        try check(!FileManager.default.fileExists(atPath: gate.path), "stale cancellation gate")
        mark("hold-after", priorPID)
        let held = ResultBox<Decoder.RasterReply>()
        let id = client.testRaster(file, pages: pages, fault: .hold, slot: 1, completion: held.finish)
        let deadline = DispatchTime.now() + .seconds(8)
        var heldPID: Int32?
        repeat {
            if let value = try? String(contentsOf: gate, encoding: .utf8) {
                heldPID = Int32(value.trimmingCharacters(in: .whitespacesAndNewlines))
                break
            }
            usleep(10_000)
        } while DispatchTime.now() < deadline
        guard let heldPID, heldPID > 0, heldPID != priorPID else {
            client.cancel(id)
            throw CheckError(errorDescription: "DjVu batch: did not observe the held worker through the log gate")
        }

        // The second submission supersedes the first pending request. Its cancellation
        // acknowledges that the replacement is queued behind the still-active hold.
        let superseded = ResultBox<Decoder.RasterReply>()
        client.render(file, pages: [last], completion: superseded.finish)
        let replacement = ResultBox<Decoder.RasterReply>()
        client.render(file, pages: [last], completion: replacement.finish)
        try expect(.cancelled) { _ = try superseded.wait(seconds: 2) }
        client.cancel(id)
        // Cancellation must be a request-level error, never a usable prefix reply.
        try expect(.cancelled) { _ = try held.wait() }
        mark("hold", heldPID)
        try recover("hold-recovery", after: heldPID, from: replacement.wait())
        print("PASS: DjVu batch outcomes and pixels")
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
        func wait(seconds: Int = 20) throws -> Value {
            guard ready.wait(timeout: .now() + .seconds(seconds)) == .success, let result else {
                throw CheckError(errorDescription: "DjVu XPC reply timed out.")
            }
            return try result.get()
        }
    }
}
#endif
