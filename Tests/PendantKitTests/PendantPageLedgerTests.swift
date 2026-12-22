import Foundation
import XCTest
@testable import PendantKit

final class PendantPageLedgerTests: XCTestCase {
    // MARK: journal and recovery

    private func tempVault() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ledger-journal-\(UUID().uuidString)", isDirectory: true)
    }

    private func pageIdentity(_ n: Int) -> PendantPageIdentity {
        PendantPageIdentity(deviceID: "dev", sessionID: "7", runID: "1", sequence: n, pageIndex: n)
    }

    private func journalLineCount(_ root: URL) -> Int {
        ((try? String(contentsOf: root.appendingPathComponent("pendant-page-ledger.journal"), encoding: .utf8)) ?? "")
            .split(separator: "\n").count
    }

    func testStoringPagesWritesAJournalLineEachAndReopeningReplaysThem() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        for n in 1...3 { try ledger.ingest(Data("page \(n)".utf8), for: pageIdentity(n)) }
        try ledger.markFailed(pageIdentity(2), reason: "test")
        try ledger.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pendant-page-ledger.json").path), "no snapshot rewrite per page")
        XCTAssertEqual(journalLineCount(root), 4)

        let reopened = try PendantPageLedger(rootURL: root)
        XCTAssertEqual(reopened.recordCount, 3)
        XCTAssertEqual(reopened.record(for: pageIdentity(2))?.state, .failed, "a later line replaces an earlier one")
    }

    /// The Mac that does not sync the pendant reads the vault that the other Mac appends to.
    func testReadOnlySnapshotSeesNewPagesAndNeverWrites() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = try PendantPageLedger(rootURL: root)
        try owner.ingest(Data("one".utf8), for: pageIdentity(1))
        XCTAssertEqual(try PendantPageLedger.readOnlySnapshot(rootURL: root).recordCount, 1)
        try owner.ingest(Data("two".utf8), for: pageIdentity(2))

        let reader = try PendantPageLedger.readOnlySnapshot(rootURL: root)
        XCTAssertEqual(reader.recordCount, 2, "a new snapshot sees what the owner stored since")
        XCTAssertThrowsError(try reader.ingest(Data("x".utf8), for: pageIdentity(3)))
        XCTAssertThrowsError(try reader.remove([pageIdentity(1)]))
        XCTAssertThrowsError(try reader.markFailed(pageIdentity(1), reason: "no"))
        XCTAssertEqual(journalLineCount(root), 2)
    }

    /// Raw files that the journal has not caught up with (a sync service delivers them in any order)
    /// must not get records written by a reader.
    func testReadOnlySnapshotDoesNotRecoverOrphanedPages() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = try PendantPageLedger(rootURL: root)
        try owner.ingest(Data("one".utf8), for: pageIdentity(1))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("pendant-page-ledger.journal"))

        XCTAssertEqual(try PendantPageLedger.readOnlySnapshot(rootURL: root).recordCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pendant-page-ledger.journal").path))
        XCTAssertEqual(try PendantPageLedger(rootURL: root).recordCount, 1, "the owner recovers it")
    }

    func testAJournalLineCutShortByACrashIsIgnored() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        try ledger.ingest(Data("one".utf8), for: pageIdentity(1))
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent("pendant-page-ledger.journal"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"identity":{"deviceID":"dev","sess"#.utf8))
        try handle.close()
        XCTAssertEqual(try PendantPageLedger(rootURL: root).recordCount, 1)
    }

    func testALongJournalIsFoldedIntoTheSnapshotAndRemovalRewritesIt() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root, journalCompactionThreshold: 3)
        for n in 1...7 { try ledger.ingest(Data("page \(n)".utf8), for: pageIdentity(n)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("pendant-page-ledger.json").path))
        XCTAssertLessThan(journalLineCount(root), 3)
        XCTAssertEqual(try PendantPageLedger(rootURL: root).recordCount, 7)

        try ledger.remove([pageIdentity(1), pageIdentity(2)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pendant-page-ledger.journal").path))
        let reopened = try PendantPageLedger(rootURL: root)
        XCTAssertEqual(reopened.records.map(\.identity.sequence).sorted(), [3, 4, 5, 6, 7])
    }

    func testAJournalLineForAPageWhoseFileIsGoneIsSkipped() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        try ledger.ingest(Data("one".utf8), for: pageIdentity(1))
        try ledger.ingest(Data("two".utf8), for: pageIdentity(2))
        try FileManager.default.removeItem(at: try ledger.rawPageURL(for: pageIdentity(1)))
        XCTAssertEqual(try PendantPageLedger(rootURL: root).records.map(\.identity), [pageIdentity(2)])
    }

    func testARawPageWithNoRecordGetsOneWhenTheLedgerOpens() throws {
        let root = tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        try ledger.ingest(Data("one".utf8), for: pageIdentity(1))
        // The app stopped after writing this file and before noting it.
        let lost = pageIdentity(5)
        let url = try ledger.rawPageURL(for: lost)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("lost page".utf8).write(to: url)

        let reopened = try PendantPageLedger(rootURL: root)
        XCTAssertEqual(reopened.recordCount, 2)
        let record = try XCTUnwrap(reopened.record(for: lost))
        XCTAssertEqual(record.rawPageHash, PendantPageLedger.sha256Hex(Data("lost page".utf8)))
        XCTAssertEqual(record.state, .received)
        XCTAssertEqual(try PendantPageLedger(rootURL: root).recordCount, 2, "recovered once, not again")
        XCTAssertEqual(journalLineCount(root), 2)
    }

    func testOneLedgerPerFolderSoADeletionCannotUndoAStoredPageOrBringBackADeletedOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shared-ledger-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = try PendantPageLedger.shared(rootURL: root)
        let pipeline = try PendantPageLedger.shared(rootURL: root.appendingPathComponent(".", isDirectory: true))
        XCTAssertTrue(client === pipeline, "the same folder gives the same ledger, however the path is spelled")

        func identity(_ n: Int) -> PendantPageIdentity { PendantPageIdentity(deviceID: "d", sessionID: "s", runID: "r", sequence: n, pageIndex: n) }
        try client.ingest(Data("one".utf8), for: identity(1))
        try client.ingest(Data("two".utf8), for: identity(2))
        try pipeline.remove([identity(1)])                       // the user deletes a recording while a sync runs
        try client.ingest(Data("three".utf8), for: identity(3)) // the sync stores one more page
        let onDisk = try PendantPageLedger(rootURL: root).records.map(\.identity).sorted { $0.sequence < $1.sequence }
        XCTAssertEqual(onDisk, [identity(2), identity(3)], "the deleted page stays deleted and the new page is kept")
    }

    func testIngestPersistsRawPageAndReloadsLedger() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = pageIdentity()
        let payload = Data("raw pendant page".utf8)

        let ledger = try PendantPageLedger(rootURL: root)
        let result = try ledger.ingest(payload, for: identity, receivedAt: Date(timeIntervalSince1970: 1_700_000_000))
        guard case .stored(let record) = result else { return XCTFail("Expected initial storage") }
        XCTAssertEqual(record.rawPageHash, "d858298ca1a42cbd6262468712a1c4e3c93e845f0f95c8f4e4a0e34bd025cf39")
        XCTAssertEqual(record.state, .received)
        XCTAssertEqual(try Data(contentsOf: ledger.rawPageURL(for: identity)), payload)

        let reloaded = try PendantPageLedger(rootURL: root)
        XCTAssertEqual(reloaded.record(for: identity), record)
        XCTAssertEqual(reloaded.records.count, 1)
    }

    func testIdenticalIngestIsIdempotentAndDifferentPayloadCollides() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        let identity = pageIdentity()
        let payload = Data([1, 2, 3])
        _ = try ledger.ingest(payload, for: identity)

        guard case .duplicate = try ledger.ingest(payload, for: identity) else {
            return XCTFail("Expected duplicate result")
        }
        XCTAssertThrowsError(try ledger.ingest(Data([4]), for: identity)) { error in
            guard case .payloadCollision(let collisionID, _, _) = error as? PendantPageLedgerError else {
                return XCTFail("Expected payload collision, got \(error)")
            }
            XCTAssertEqual(collisionID, identity)
        }
    }

    func testVerificationRequiresMatchingRawAndAudioHashBeforeCleanup() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        let identity = pageIdentity()
        _ = try ledger.ingest(Data([9]), for: identity)
        let hash = try XCTUnwrap(ledger.record(for: identity)?.rawPageHash)

        XCTAssertThrowsError(try ledger.markVerified(identity, rawPageHash: "wrong", audioHash: "audio"))
        try ledger.markVerified(identity, rawPageHash: hash, audioHash: "")
        XCTAssertFalse(ledger.permitsDeviceCleanup(for: identity))
        try ledger.markVerified(identity, rawPageHash: hash, audioHash: "audio-sha256")
        XCTAssertTrue(ledger.permitsDeviceCleanup(for: identity))

        let reloaded = try PendantPageLedger(rootURL: root)
        XCTAssertEqual(reloaded.record(for: identity)?.state, .verified)
        XCTAssertTrue(reloaded.permitsDeviceCleanup(for: identity))
    }

    func testRemoveDeletesOnlyTheNamedPagesAndSurvivesReload() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        let keep = PendantPageIdentity(deviceID: "device", sessionID: "session", runID: "run", sequence: 1, pageIndex: 1)
        let drop = PendantPageIdentity(deviceID: "device", sessionID: "session", runID: "run", sequence: 2, pageIndex: 2)
        try ledger.ingest(Data([1]), for: keep)
        try ledger.ingest(Data([2]), for: drop)
        let dropURL = try ledger.rawPageURL(for: drop)

        XCTAssertEqual(try ledger.remove([drop, drop]), 1, "a page already gone counts as nothing removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dropURL.path))
        XCTAssertNil(ledger.record(for: drop))
        XCTAssertNotNil(ledger.record(for: keep))
        XCTAssertEqual(try PendantPageLedger(rootURL: root).records.map(\.identity), [keep])
    }

    func testRemoveRejectsUnsafeIdentitiesBeforeTouchingAnything() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        let good = PendantPageIdentity(deviceID: "device", sessionID: "session", runID: "run", sequence: 1, pageIndex: 1)
        try ledger.ingest(Data([1]), for: good)
        let unsafe = PendantPageIdentity(deviceID: "..", sessionID: "session", runID: "run", sequence: 1, pageIndex: 1)
        XCTAssertThrowsError(try ledger.remove([good, unsafe]))
        XCTAssertNotNil(ledger.record(for: good))
    }

    func testUnsafeIdentityCannotEscapeVault() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try PendantPageLedger(rootURL: root)
        let unsafe = PendantPageIdentity(deviceID: "../outside", sessionID: "session", runID: "run", sequence: 0, pageIndex: 0)

        XCTAssertThrowsError(try ledger.ingest(Data([1]), for: unsafe)) { error in
            XCTAssertEqual(error as? PendantPageLedgerError, .unsafeIdentifier("../outside"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("outside").path))
    }

    private func pageIdentity() -> PendantPageIdentity {
        PendantPageIdentity(deviceID: "device-01", sessionID: "session_01", runID: "run.01", sequence: 3, pageIndex: 7)
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PendantPageLedgerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
