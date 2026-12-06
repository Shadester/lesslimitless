import COpus
import Foundation
import XCTest
@testable import PendantKit

final class PendantMetadataPathTests: XCTestCase {
    private struct Fixture {
        let vault: URL
        let exports: URL
        let ledger: PendantPageLedger
    }

    /// Two encounters (a gap of 10 minutes between them), the first made of two bursts; one page of the second burst fails.
    private func makeFixture() throws -> Fixture {
        let vault = try makeRoot(), exports = try makeRoot()
        let ledger = try PendantPageLedger(rootURL: vault)
        let packets = try encodedPackets(count: 10)
        var packetIndex = 0
        func add(session: String, sequence: Int, timestamp: UInt64) throws {
            let identity = PendantPageIdentity(deviceID: "dev", sessionID: session, runID: "1", sequence: sequence, pageIndex: packetIndex)
            _ = try ledger.ingest(opusPage(timestamp: timestamp, opus: packets[packetIndex]), for: identity)
            packetIndex += 1
        }
        for n in 0..<3 { try add(session: "1", sequence: n, timestamp: 1_800_000_000_000 + UInt64(n) * 20) }
        for n in 0..<2 { try add(session: "2", sequence: n, timestamp: 1_800_000_030_000 + UInt64(n) * 20) }
        for n in 0..<3 { try add(session: "3", sequence: n, timestamp: 1_800_000_900_000 + UInt64(n) * 20) }
        try ledger.markFailed(PendantPageIdentity(deviceID: "dev", sessionID: "3", runID: "1", sequence: 1, pageIndex: 6), reason: "corrupt")
        return Fixture(vault: vault, exports: exports, ledger: ledger)
    }

    func testEncountersAndOffsetsFromStoredFactsMatchThoseFromReadingEveryPage() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.vault); try? FileManager.default.removeItem(at: fixture.exports) }
        let pipeline = try PendantVaultSessionPipeline(ledger: fixture.ledger)
        let full = pipeline.loadAndAssemble().assembly.sessions
        let facts = pipeline.metadataSessions().sessions
        XCTAssertEqual(full.count, 2)
        XCTAssertEqual(facts.count, full.count)
        for (a, b) in zip(full, facts) {
            XCTAssertEqual(a.contributions.map(\.identity), b.contributions.map(\.identity))
            XCTAssertEqual(a.contributions.map(\.timestamp), b.contributions.map(\.timestamp))
            XCTAssertEqual(a.contributions.map(\.sampleCounts), b.contributions.map(\.sampleCounts))
            XCTAssertEqual(a.openingBoundary, b.openingBoundary)
            XCTAssertEqual(a.closingBoundary, b.closingBoundary)
            XCTAssertEqual(PendantVaultSessionPipeline.audioOffsets(of: a), PendantVaultSessionPipeline.audioOffsets(of: b))
            XCTAssertEqual(PendantVaultSessionPipeline.pageKeys(for: a), PendantVaultSessionPipeline.pageKeys(for: b))
            XCTAssertEqual(PendantVaultSessionPipeline.encounterKey(for: a), PendantVaultSessionPipeline.encounterKey(for: b))
        }
    }

    func testAnUnchangedVaultReadsNoRawPageAndANewPageReadsOnlyItself() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.vault); try? FileManager.default.removeItem(at: fixture.exports) }
        let pipeline = try PendantVaultSessionPipeline(ledger: fixture.ledger)

        let before = PendantPageIndex.rawReadCount
        let first = try pipeline.exportToLibrary(wavRootURL: fixture.exports)
        XCTAssertEqual(first.exportedSessions.count, 2)
        XCTAssertGreaterThan(PendantPageIndex.rawReadCount, before, "a new vault is read")

        let settled = PendantPageIndex.rawReadCount
        let second = try pipeline.exportToLibrary(wavRootURL: fixture.exports)
        XCTAssertEqual(PendantPageIndex.rawReadCount, settled, "nothing is read when nothing changed")
        XCTAssertEqual(second.exportedSessions.map(\.archiveID), first.exportedSessions.map(\.archiveID))
        XCTAssertEqual(second.exportedSessions.map(\.pageOffsets), first.exportedSessions.map(\.pageOffsets))
        XCTAssertEqual(second.exportedSessions.map(\.export.manifest), first.exportedSessions.map(\.export.manifest))
        _ = pipeline.pageAudioOffsets(forEncounterKey: first.exportedSessions[0].encounterKey)
        _ = pipeline.allEncounterPageOffsets()
        XCTAssertEqual(PendantPageIndex.rawReadCount, settled, "offsets come from the stored facts too")

        // The pendant adds a page to the second encounter: its page is read once for the index and once for the
        // export; the first encounter is not read at all.
        let packet = try encodedPackets(count: 1)[0]
        let identity = PendantPageIdentity(deviceID: "dev", sessionID: "3", runID: "1", sequence: 3, pageIndex: 99)
        _ = try fixture.ledger.ingest(opusPage(timestamp: 1_800_000_900_080, opus: packet), for: identity)
        let grown = try pipeline.exportToLibrary(wavRootURL: fixture.exports)
        XCTAssertEqual(PendantPageIndex.rawReadCount - settled, 1 + 3, "the new page for the index, then the grown encounter's three usable pages for the export")
        XCTAssertEqual(grown.exportedSessions[0].archiveID, first.exportedSessions[0].archiveID)
        XCTAssertNotEqual(grown.exportedSessions[1].archiveID, first.exportedSessions[1].archiveID)
    }

    func testAPageChangedOnDiskIsLeftOutAloneAndReported() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.vault); try? FileManager.default.removeItem(at: fixture.exports) }
        let pipeline = try PendantVaultSessionPipeline(ledger: fixture.ledger)
        _ = try pipeline.exportToLibrary(wavRootURL: fixture.exports)

        let victim = PendantPageIdentity(deviceID: "dev", sessionID: "1", runID: "1", sequence: 1, pageIndex: 1)
        try Data("tampered, and of another size".utf8).write(to: try fixture.ledger.rawPageURL(for: victim))
        let report = try pipeline.exportToLibrary(wavRootURL: fixture.exports)
        XCTAssertTrue(report.failedPages.contains { if case .rawPageHashMismatch(let identity, _, _) = $0 { return identity == victim } else { return false } })
        let first = try XCTUnwrap(report.exportedSessions.first)
        XCTAssertEqual(first.pageOffsets.count, 4, "the other pages of the encounter are kept")
        XCTAssertEqual(first.lostPages, 1)
    }

    // MARK: helpers

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MetadataPath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func encodedPackets(count: Int) throws -> [Data] {
        var error: Int32 = 0
        guard let encoder = opus_encoder_create(16_000, 1, OPUS_APPLICATION_AUDIO, &error) else { throw NSError(domain: "MetadataPath", code: Int(error)) }
        defer { opus_encoder_destroy(encoder) }
        return try (0..<count).map { frame in
            let input = (0..<320).map { Float(sin(Double($0 + frame * 7) * .pi * 2 / 32)) * 0.5 }
            var output = Array(repeating: UInt8.zero, count: OpusDecoder.maximumPacketBytes)
            let length = opus_encode_float(encoder, input, 320, &output, Int32(output.count))
            guard length > 0 else { throw NSError(domain: "MetadataPath", code: Int(length)) }
            return Data(output.prefix(Int(length)))
        }
    }

    private func opusPage(timestamp: UInt64, opus: Data) -> Data {
        func varint(_ value: UInt64, _ data: inout Data) {
            var v = value
            while v >= 0x80 { data.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            data.append(UInt8(v))
        }
        var audio = Data()
        varint(4 << 3 | 2, &audio); varint(UInt64(opus.count), &audio); audio.append(opus)
        varint(10 << 3, &audio); varint(1, &audio)
        varint(11 << 3, &audio); varint(1, &audio)
        var chunk = Data()
        varint(2 << 3 | 2, &chunk); varint(UInt64(audio.count), &chunk); chunk.append(audio)
        var page = Data()
        varint(1 << 3, &page); varint(timestamp, &page)
        varint(3 << 3 | 2, &page); varint(UInt64(chunk.count), &page); page.append(chunk)
        return page
    }
}
