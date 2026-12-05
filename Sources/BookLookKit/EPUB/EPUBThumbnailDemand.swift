import Foundation

/// Pending work is derived from the latest viewport. The active slot stays
/// occupied after revocation until its callback/cancellation has drained.
struct EPUBThumbnailDemand {
    struct Ticket: Equatable {
        let page: Int
        fileprivate let id = UUID()
    }

    private(set) var rows: [Int] = []
    private(set) var active: Ticket?
    private var revoked = false

    /// Returns true only on the transition that requires cancellation.
    @discardableResult
    mutating func replace(with rows: [Int]) -> Bool {
        self.rows = rows
        guard let active, !rows.contains(active.page) else { return false }
        return revoke()
    }

    @discardableResult
    mutating func revoke() -> Bool {
        guard active != nil, !revoked else { return false }
        revoked = true
        return true
    }

    mutating func begin(_ page: Int) -> Ticket? {
        guard active == nil, rows.contains(page) else { return nil }
        let ticket = Ticket(page: page)
        active = ticket
        revoked = false
        return ticket
    }

    func accepts(_ ticket: Ticket) -> Bool {
        active == ticket && !revoked && rows.contains(ticket.page)
    }

    mutating func finish(_ ticket: Ticket) {
        guard active == ticket else { return }
        active = nil
        revoked = false
    }
}
