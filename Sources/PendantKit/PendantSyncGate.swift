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
