import Darwin
import Foundation
import os

private let logger = Logger(subsystem: "local.booklook", category: "DjVuSupervisor")

enum WorkerProcess {
    struct Outcome {
        let status: DjVuReplyStatus
        var data = Data()
        var pid: pid_t = 0
        var unreaped: pid_t?
    }

    enum Request {
        case single(DjVuRequest)
        case raster(DjVuRasterBatch)

        init?(data: Data) {
            if let batch = DjVuRasterBatch(data: data) { self = .raster(batch) }
            else if let single = DjVuRequest(data: data) { self = .single(single) }
            else { return nil }
        }

        var isRaster: Bool {
            if case .raster = self { return true }
            return false
        }

        var words: [Int32] {
            switch self {
            case .single(let request): return request.words
            case .raster(let batch): return batch.words
            }
        }
    }

    static func run(_ request: Request, input fd: Int32, cancelled: () -> Bool) -> Outcome {
        var fileInfo = stat()
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, flags & O_ACCMODE == O_RDONLY, fstat(fd, &fileInfo) == 0,
              fileInfo.st_mode & S_IFMT == S_IFREG else { return Outcome(status: .invalidRequest) }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "BookLookDjVuWorker") else {
            return Outcome(status: .workerStopped)
        }
        // Duplicate both sources away from the fixed worker descriptors, and
        // close everything not explicitly mapped in the child.
        let input = fcntl(fd, F_DUPFD_CLOEXEC, 10)
        guard input >= 0 else { return Outcome(status: .workerStopped) }
        defer { close(input) }
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return Outcome(status: .workerStopped) }
        var output = fcntl(ends[1], F_DUPFD_CLOEXEC, 10)
        close(ends[1])
        let reader = ends[0]
        defer { close(reader) }
        guard output >= 0 else { return Outcome(status: .workerStopped) }
        defer { if output >= 0 { close(output) } }
        if cancelled() || fcntl(reader, F_SETFL, O_NONBLOCK) != 0 {
            return Outcome(status: cancelled() ? .cancelled : .workerStopped)
        }
        var ack: Int32 = -1
        var childAck: Int32 = -1
        defer { if ack >= 0 { close(ack) }; if childAck >= 0 { close(childAck) } }
        if case .raster = request {
            var pair = [Int32](repeating: -1, count: 2)
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return Outcome(status: .workerStopped) }
            ack = pair[0]
            childAck = fcntl(pair[1], F_DUPFD_CLOEXEC, 10)
            close(pair[1])
            var enabled: Int32 = 1
            guard childAck >= 0, fcntl(ack, F_SETFL, O_NONBLOCK) == 0,
                  setsockopt(ack, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
            else { return Outcome(status: .workerStopped) }
        }
        let (pid, spawnError) = executable.withUnsafeFileSystemRepresentation { path -> (pid_t, Int32) in
            guard let path else { return (0, EINVAL) }
            return spawn(path, input: input, output: output, ack: childAck, words: request.words)
        }
        if childAck >= 0 { close(childAck); childAck = -1 }
        // EOF on the output pipe must reflect the worker, not our own writer.
        close(output)
        output = -1
        guard spawnError == 0 else {
            logger.error("cannot start DjVu worker: errno=\(spawnError)")
            return Outcome(status: .workerStopped)
        }
        #if DEBUG
        logger.notice("started worker \(pid)")
        #endif
        switch request {
        case .single(let single): return collect(single, from: pid, reader: reader, cancelled: cancelled)
        case .raster(let batch): return collectRaster(batch, from: pid, reader: reader, ack: ack, cancelled: cancelled)
        }
    }

    private static func spawn(_ path: UnsafePointer<CChar>, input: Int32, output: Int32, ack: Int32,
                              words: [Int32]) -> (pid_t, Int32) {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        let initActions = posix_spawn_file_actions_init(&actions)
        guard initActions == 0 else { return (0, initActions) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let initAttributes = posix_spawnattr_init(&attributes)
        guard initAttributes == 0 else { return (0, initAttributes) }
        defer { posix_spawnattr_destroy(&attributes) }
        for status in [posix_spawn_file_actions_adddup2(&actions, input, 3),
                       posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO),
                       posix_spawnattr_setflags(&attributes, Int16(bitPattern: UInt16(POSIX_SPAWN_CLOEXEC_DEFAULT)))]
        where status != 0 { return (0, status) }
        if ack >= 0 {
            let status = posix_spawn_file_actions_adddup2(&actions, ack, STDIN_FILENO)
            guard status == 0 else { return (0, status) }
        }
        let arguments = words.map { strdup(String($0)) }
        defer { for pointer in arguments { free(pointer) } }
        guard arguments.allSatisfy({ $0 != nil }) else { return (0, ENOMEM) }
        var argv = [UnsafeMutablePointer(mutating: path)] + arguments + [nil]
        // No environment or document pathname goes to the worker.
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attributes, &argv, &environment)
        return (pid, status)
    }

    private static func collect(_ request: DjVuRequest, from pid: pid_t, reader: Int32,
                                cancelled: () -> Bool) -> Outcome {
        let limit = 4 + request.responseBytes
        var bytes = Data(capacity: min(limit, 64 * 1024))
        var scratch = [UInt8](repeating: 0, count: min(limit + 1, 64 * 1024))
        var eof = false
        var exitStatus: Int32 = 0
        var exited = false
        let deadline = DispatchTime.now() + .seconds(12)
        let budget = WorkerMemory.defaultBudget
        var nextSample = DispatchTime.now()
        while true {
            if cancelled() {
                return stop(pid, reason: .cancelled, exited: exited)
            }
            if DispatchTime.now() >= deadline {
                return stop(pid, reason: .timeout, exited: exited)
            }
            let now = DispatchTime.now()
            if !exited, now >= nextSample {
                nextSample = now + .milliseconds(10)
                if let sample = WorkerMemory.sample(pid) {
                    if sample.peak > budget {
                        logger.notice("worker \(pid) exceeds budget: \(sample.metric.rawValue, privacy: .public)=\(sample.peak) B budget=\(budget) B")
                        return stop(pid, reason: .overBudget, exited: false)
                    }
                }
            }
            var received = 0
            if !eof {
                received = scratch.withUnsafeMutableBytes { read(reader, $0.baseAddress!, $0.count) }
                if received > 0 {
                    guard received <= limit - bytes.count else {
                        return stop(pid, reason: .workerStopped, exited: exited)
                    }
                    bytes.append(contentsOf: scratch.prefix(received))
                } else if received == 0 {
                    eof = true
                } else if errno != EAGAIN && errno != EINTR {
                    return stop(pid, reason: .workerStopped, exited: exited)
                }
            }
            if !exited {
                let result = waitpid(pid, &exitStatus, WNOHANG)
                if result == pid {
                    exited = true
                    logReap(pid, status: exitStatus)
                    guard exitStatus == 0 else { return Outcome(status: .workerStopped, pid: pid) }
                } else if result < 0 && errno != EINTR {
                    return Outcome(status: .workerStopped, pid: pid, unreaped: errno == ECHILD ? nil : pid)
                }
            }
            if exited && eof { break }
            if received <= 0 { usleep(5_000) }
        }
        guard bytes.count >= 4 else { return Outcome(status: .workerStopped, pid: pid) }
        let code = bytes.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
        guard (0...3).contains(code), let status = DjVuReplyStatus(rawValue: code),
              (status == .ok ? request.acceptsResponse(bytes: bytes.count - 4) : bytes.count == 4)
        else { return Outcome(status: .workerStopped, pid: pid) }
        return Outcome(status: status, data: Data(bytes.dropFirst(4)), pid: pid)
    }

    private static func collectRaster(_ batch: DjVuRasterBatch, from pid: pid_t, reader: Int32, ack: Int32,
                                      cancelled: () -> Bool) -> Outcome {
        let limit = batch.maximumReplyBytes
        // The request already bounds the exact worst case. Reserve once so
        // repeated growth does not transiently hold two large raster buffers.
        var bytes = Data(capacity: limit)
        var scratch = [UInt8](repeating: 0, count: min(limit + 1, 64 * 1024))
        var frames = RasterFrames(batch: batch)
        var acknowledged: Int?
        var exited = false
        var eof = false
        var exitStatus: Int32 = 0
        let deadline = DispatchTime.now() + .seconds(12)
        var nextSample = DispatchTime.now()
        var peak: WorkerMemory?

        func failed(_ stopped: Outcome) -> Outcome {
            guard stopped.status != .cancelled, stopped.unreaped == nil else { return stopped }
            bytes.removeSubrange(frames.completedBytes..<bytes.count)
            if let page = frames.activePage, acknowledged == page {
                bytes += RasterFrames.header(.start, page: page)
                bytes += RasterFrames.header(.terminal, page: page, value: stopped.status.rawValue)
            }
            // A budget stop outside an acknowledged page is not a page-size diagnosis.
            let status = stopped.status == .overBudget && acknowledged == nil ? .workerStopped : stopped.status
            return Outcome(status: status, data: bytes, pid: pid)
        }

        while true {
            if cancelled() { return stop(pid, reason: .cancelled, exited: exited) }
            if DispatchTime.now() >= deadline { return failed(stop(pid, reason: .timeout, exited: exited)) }
            var received = 0
            var newPage: Int?
            if !eof {
                received = scratch.withUnsafeMutableBytes { read(reader, $0.baseAddress!, $0.count) }
                if received > 0 {
                    guard received <= limit - bytes.count else {
                        return stop(pid, reason: .workerStopped, exited: exited)
                    }
                    bytes.append(contentsOf: scratch.prefix(received))
                    guard frames.consume(bytes, pageIsAcknowledged: { $0 == acknowledged },
                                         onStart: { newPage = $0; return true }) else {
                        return stop(pid, reason: .workerStopped, exited: exited)
                    }
                    if acknowledged != frames.activePage { acknowledged = nil }
                } else if received == 0 {
                    eof = true
                } else if errno != EAGAIN && errno != EINTR {
                    return failed(stop(pid, reason: .workerStopped, exited: exited))
                }
            }
            let now = DispatchTime.now()
            if !exited, now >= nextSample || newPage != nil {
                nextSample = now + .milliseconds(10)
                if let sample = WorkerMemory.sample(pid) {
                    if peak == nil || peak?.metric != sample.metric || sample.peak > (peak?.peak ?? 0) { peak = sample }
                    var budget = WorkerMemory.defaultBudget
                    #if DEBUG
                    if batch.debugFault == .lowBudget, frames.activeTileCount > 0,
                       acknowledged == batch.pages[batch.debugPageSlot].index { budget = 1 }
                    #endif
                    if sample.peak > budget {
                        logger.notice("worker \(pid) exceeds budget: \(sample.metric.rawValue, privacy: .public)=\(sample.peak) B budget=\(budget) B")
                        return failed(stop(pid, reason: .overBudget, exited: false))
                    }
                }
            }
            if !exited, let page = newPage {
                var byte: UInt8 = 1
                var sent: Int
                repeat { sent = Darwin.write(ack, &byte, 1) } while sent < 0 && errno == EINTR
                guard sent == 1 else { return failed(stop(pid, reason: .workerStopped, exited: false)) }
                acknowledged = page
                #if DEBUG
                logger.notice("worker \(pid) raster page \(page) started")
                #endif
            }
            if !exited {
                let result = waitpid(pid, &exitStatus, WNOHANG)
                if result == pid {
                    exited = true
                    logReap(pid, status: exitStatus)
                    if let peak {
                        logger.info("worker \(pid) peak \(peak.metric.rawValue, privacy: .public)=\(peak.peak) B budget=\(WorkerMemory.defaultBudget) B")
                    } else if exitStatus == 0 {
                        logger.error("worker \(pid) memory measurement unavailable")
                    }
                } else if result < 0 && errno != EINTR {
                    return failed(Outcome(status: .workerStopped, pid: pid, unreaped: errno == ECHILD ? nil : pid))
                }
            }
            if exited && eof { break }
            if received <= 0, !eof {
                var event = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
                _ = poll(&event, 1, 5)
                continue
            }
            if received <= 0 { usleep(5_000) }
        }
        guard exitStatus == 0 else { return failed(Outcome(status: .workerStopped, pid: pid)) }
        guard frames.completedBytes == bytes.count else { return Outcome(status: .workerStopped, pid: pid) }
        if frames.outcomes.last?.status == .timeout { return Outcome(status: .timeout, data: bytes, pid: pid) }
        guard frames.outcomes.count == batch.pages.count else { return failed(Outcome(status: .workerStopped, pid: pid)) }
        return Outcome(status: .ok, data: bytes, pid: pid)
    }

    private static func logReap(_ pid: pid_t, status: Int32) {
        logger.notice("reaped worker \(pid) status=\(status) bundle=\(Bundle.main.bundlePath, privacy: .public)")
    }

    static func reaped(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid { logReap(pid, status: status) }
        return result == pid || (result < 0 && errno == ECHILD)
    }

    private static func stop(_ pid: pid_t, reason: DjVuReplyStatus, exited: Bool) -> Outcome {
        if exited { return Outcome(status: reason, pid: pid) }
        // The PID cannot be reused before this child is reaped. On failure
        // the supervisor retains ownership and will not start a new child.
        let sent = kill(pid, SIGKILL) == 0
        if !sent && errno != ESRCH {
            logger.error("cannot stop DjVu worker \(pid): errno=\(errno)")
        }
        let grace = DispatchTime.now() + .milliseconds(250)
        repeat {
            var status: Int32 = 0
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                logReap(pid, status: status)
                let confirmed = sent && status & 0x7f == SIGKILL
                return Outcome(status: reason == .overBudget && !confirmed ? .workerStopped : reason, pid: pid)
            }
            if waited < 0 && errno == ECHILD { break }
            usleep(5_000)
        } while DispatchTime.now() < grace
        return Outcome(status: reason == .overBudget ? .workerStopped : reason, pid: pid, unreaped: pid)
    }
}
