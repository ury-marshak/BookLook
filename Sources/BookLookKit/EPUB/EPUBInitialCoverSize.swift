import Foundation

/// One preview's cover probe. Resolving its wait does not stop or join the reader.
@MainActor
final class EPUBInitialCoverSize {
    typealias Inspect = @Sendable (EPUBResource, any EPUBResourceSource, @Sendable () -> Bool) -> CGSize?

    private let deadline: ContinuousClock.Instant
    private let token = EPUBCancellation()
    private var timer: Task<Void, Never>?
    private var waiter: CheckedContinuation<CGSize?, Never>?
    private var result: CGSize??
    #if DEBUG
    var didDeliverInspection: (@MainActor () -> Void)?
    #endif

    init(deadline: ContinuousClock.Instant) {
        self.deadline = deadline
    }

    func wait() async -> CGSize? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let result {
                    continuation.resume(returning: result)
                } else if !isPending {
                    finish(nil)
                    continuation.resume(returning: nil)
                } else {
                    waiter = continuation
                    timer = Task { [weak self, deadline] in
                        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                        self?.finish(nil)
                    }
                }
            }
        } onCancel: {
            token.cancel()
            Task { @MainActor in self.finish(nil) }
        }
    }

    nonisolated func inspect(_ cover: EPUBResource?, from source: any EPUBResourceSource, using read: @escaping Inspect) {
        guard isPending else { return }
        guard let cover, EPUBCoverDimensions.supports(cover) else {
            Task { await finish(nil) }
            return
        }
        Task.detached(priority: .utility) { [self] in
            guard isPending else { return }
            let size = read(cover, source, { !self.isPending })
            await deliverInspection(size)
        }
    }

    private func deliverInspection(_ dimensions: CGSize?) {
        finish(dimensions)
        #if DEBUG
        didDeliverInspection?()
        #endif
    }

    func finish(_ dimensions: CGSize?) {
        guard result == nil else { return }
        let size = isPending ? dimensions : nil
        token.cancel()
        timer?.cancel()
        timer = nil
        result = .some(size)
        waiter?.resume(returning: size)
        waiter = nil
    }

    nonisolated private var isPending: Bool {
        !token.isCancelled && .now < deadline
    }

    nonisolated static func readCover(_ cover: EPUBResource, from source: any EPUBResourceSource,
                                      isCancelled: @Sendable () -> Bool) -> CGSize? {
        EPUBCoverDimensions.read(cover, from: source, isCancelled: isCancelled)
    }
}
