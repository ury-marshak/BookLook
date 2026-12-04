import Darwin
import Foundation
import os

private let memoryLog = Logger(subsystem: "local.booklook", category: "DjVuMemory")

private final class Owner {
    // Only accessed while the supervisor lock is held.
    var closed = false
}

private final class Job {
    let owner: Owner
    let id: UUID
    let request: WorkerProcess.Request
    let file: FileHandle
    let reply: DjVuServiceReply
    // Only accessed while the supervisor lock is held.
    var cancelled = false

    init(_ owner: Owner, _ id: UUID, _ request: WorkerProcess.Request, _ file: FileHandle, _ reply: @escaping DjVuServiceReply) {
        self.owner = owner
        self.id = id
        self.request = request
        self.file = file
        self.reply = reply
    }
}

private final class Endpoint: NSObject, DjVuServiceProtocol {
    private let supervisor: Supervisor
    private let owner: Owner

    init(supervisor: Supervisor, owner: Owner) {
        self.supervisor = supervisor
        self.owner = owner
    }

    func decode(_ file: FileHandle, id: UUID, request: Data, reply: @escaping DjVuServiceReply) {
        guard let request = WorkerProcess.Request(data: request) else {
            reply(DjVuReplyStatus.invalidRequest.rawValue, Data(), 0)
            return
        }
        supervisor.submit(Job(owner, id, request, file, reply))
    }

    func cancel(_ id: UUID) { supervisor.cancel(owner, id: id) }
}

private final class Supervisor: NSObject, NSXPCListenerDelegate {
    private let queue = DispatchQueue(label: "local.booklook.djvu-worker")
    private let lock = NSLock()
    private var active: Job?
    private var pending: Job?
    // Only accessed by queue. Retains ownership if a killed worker was not reaped in time.
    private var unreapedWorker: pid_t?

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let owner = Owner()
        connection.exportedInterface = NSXPCInterface(with: DjVuServiceProtocol.self)
        connection.exportedObject = Endpoint(supervisor: self, owner: owner)
        connection.invalidationHandler = { [weak self] in self?.cancel(owner, id: nil) }
        connection.interruptionHandler = { [weak self] in self?.cancel(owner, id: nil) }
        connection.resume()
        return true
    }

    func submit(_ job: Job) {
        let replaced: Job? = lock.withLock {
            if job.owner.closed { return job }
            if active == nil {
                active = job
                queue.async { self.run(job) }
                return nil
            }
            let replaced = pending
            pending = job
            return replaced
        }
        replaced?.reply(DjVuReplyStatus.cancelled.rawValue, Data(), 0)
    }

    func cancel(_ owner: Owner, id: UUID?) {
        let removed: Job? = lock.withLock {
            if id == nil { owner.closed = true }
            if let active, active.owner === owner, id == nil || id == active.id {
                active.cancelled = true
            }
            guard let pending, pending.owner === owner, id == nil || id == pending.id else { return nil }
            self.pending = nil
            return pending
        }
        removed?.reply(DjVuReplyStatus.cancelled.rawValue, Data(), 0)
    }

    private func run(_ job: Job) {
        let result: WorkerProcess.Outcome
        if lock.withLock({ job.cancelled }) {
            result = .init(status: .cancelled)
        } else if unreapedWorker != nil {
            result = .init(status: .workerStopped)
        } else {
            result = WorkerProcess.run(job.request, input: job.file.fileDescriptor) { self.lock.withLock { job.cancelled } }
            if let pid = result.unreaped {
                unreapedWorker = pid
                finishReaping(pid)
            }
        }
        let cancelled = lock.withLock {
            active = pending
            pending = nil
            if let active { queue.async { self.run(active) } }
            return job.cancelled
        }
        if job.request.isRaster, let sample = WorkerMemory.sample(getpid()) {
            memoryLog.info("supervisor peak \(sample.metric.rawValue, privacy: .public)=\(sample.peak) B")
        }
        if cancelled {
            job.reply(DjVuReplyStatus.cancelled.rawValue, Data(), result.pid)
        } else {
            job.reply(result.status.rawValue, result.data, result.pid)
        }
    }

    private func finishReaping(_ pid: pid_t) {
        if WorkerProcess.reaped(pid) {
            unreapedWorker = nil
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(100)) { self.finishReaping(pid) }
        }
    }
}

let listener = NSXPCListener.service()
private let supervisor = Supervisor()
listener.delegate = supervisor
listener.resume()
