import Foundation

/// Decides how far the pendant may free its flash after a download. The pendant's
/// delete command means "everything up to and including this index", so it is only
/// safe up to the last page of an unbroken, ascending run of pages that were all
/// durably stored. A failed page stops the run there; a page that arrives out of
/// order cancels the acknowledgement entirely, since a lower page may still be on its way.
struct StoredPageAckTracker {
    private(set) var ackIndex: UInt64?
    private(set) var storedCount = 0
    private var blocked = false

    /// A page was durably stored. `index` is the pendant's flash page index.
    mutating func recordStored(index: UInt64?) {
        guard !blocked else { return }
        guard let index else { recordFailure(); return }
        if let ackIndex, index <= ackIndex {
            blocked = true
            self.ackIndex = nil
            storedCount = 0
            return
        }
        ackIndex = index
        storedCount += 1
    }

    /// A page could not be stored (or had no usable index). Everything before it
    /// stays eligible, nothing after it does.
    mutating func recordFailure() {
        blocked = true
    }
}
