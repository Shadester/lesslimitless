import XCTest
@testable import PendantKit

final class PendantSyncGateTests: XCTestCase {
    func testFinishesWhenAsManyPagesArriveAsThePendantHeld() {
        var gate = PendantSyncGate()
        XCTAssertNil(gate.finish(pagesReceived: 0, elapsed: 1, isIdle: false))
        gate.noteStatus(usedPages: 100)
        XCTAssertNil(gate.finish(pagesReceived: 99, elapsed: 5, isIdle: false))
        // A listening pendant keeps sending pages and never goes quiet: the target still ends the sync.
        XCTAssertEqual(gate.finish(pagesReceived: 100, elapsed: 6, isIdle: false), .caughtUp)
    }

    func testLaterStatusCountsDoNotMoveTheTarget() {
        var gate = PendantSyncGate()
        gate.noteStatus(usedPages: 100)
        gate.noteStatus(usedPages: 250) // pages written live while syncing
        XCTAssertEqual(gate.targetPages, 100)
    }

    func testIdleEndsASyncWithoutATarget() {
        let gate = PendantSyncGate()
        XCTAssertEqual(gate.finish(pagesReceived: 7, elapsed: 4, isIdle: true), .idle)
    }

    func testAnEmptyOrUnknownStatusSetsNoTarget() {
        var gate = PendantSyncGate()
        gate.noteStatus(usedPages: nil)
        gate.noteStatus(usedPages: 0)
        XCTAssertNil(gate.targetPages)
        XCTAssertNil(gate.finish(pagesReceived: 0, elapsed: 2, isIdle: false))
    }

    func testAHardLimitStopsASyncThatNeverGoesQuiet() {
        var gate = PendantSyncGate(maximumDuration: 60)
        gate.noteStatus(usedPages: 10_000)
        XCTAssertNil(gate.finish(pagesReceived: 50, elapsed: 59, isIdle: false))
        XCTAssertEqual(gate.finish(pagesReceived: 50, elapsed: 60, isIdle: false), .timedOut)
    }

    func testArrivalRateAndStorageDelayAreIndependent() throws {
        var metrics = PendantTransferMetrics()
        XCTAssertNil(metrics.averageIngestMilliseconds)
        metrics.record(received: 10, stored: 10.02)
        XCTAssertNil(metrics.pagesPerSecond)
        metrics.record(received: 10.1, stored: 10.14)
        metrics.record(received: 10.2, stored: 10.26)
        XCTAssertEqual(try XCTUnwrap(metrics.pagesPerSecond), 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(metrics.averageIngestMilliseconds), 40, accuracy: 0.001)
    }
}
