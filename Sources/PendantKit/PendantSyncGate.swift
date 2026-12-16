import Foundation

/// Decides when reading the pendant's stored pages is done. The pendant sends no "done" message, and a
/// pendant that is listening keeps producing pages and status messages, so "nothing arrived for a while"
/// alone can wait forever. Three independent ways to stop:
/// - caught up: as many pages arrived as the pendant said it held when the sync began;
/// - idle: no page arrived for the idle time;
/// - timed out: a hard limit, so a sync can never hang.
struct PendantSyncGate {
    enum Finish: Equatable { case caughtUp, idle, timedOut }

    /// Pages the pendant reported holding at the start; nil until its first status arrives.
    private(set) var targetPages: Int?
    let maximumDuration: TimeInterval

    init(maximumDuration: TimeInterval = 15 * 60) {
        self.maximumDuration = maximumDuration
    }

    /// Remember the first count the pendant reports; later counts include pages written live since.
    mutating func noteStatus(usedPages: Int?) {
        guard targetPages == nil, let usedPages, usedPages > 0 else { return }
        targetPages = usedPages
    }

    func finish(pagesReceived: Int, elapsed: TimeInterval, isIdle: Bool) -> Finish? {
        if let targetPages, pagesReceived >= targetPages { return .caughtUp }
        if isIdle { return .idle }
        if elapsed >= maximumDuration { return .timedOut }
        return nil
    }
}

/// Monotonic timestamps at the final BLE fragment and after verified ingestion.
/// Exclude status notifications, device errors and the trailing idle wait.
struct PendantTransferMetrics {
    private var first: TimeInterval?
    private var last: TimeInterval = 0
    private var count = 0
    private var delay: TimeInterval = 0

    mutating func record(received: TimeInterval, stored: TimeInterval) {
        first = min(first ?? received, received)
        last = max(last, received)
        count += 1
        delay += max(0, stored - received)
    }

    var pagesPerSecond: Double? {
        guard let first, last > first else { return nil }
        return Double(count - 1) / (last - first)
    }

    var averageIngestMilliseconds: Double? {
        count == 0 ? nil : delay * 1000 / Double(count)
    }
}
