import Foundation
import XCTest
@testable import PendantKit

final class PendantEncounterKeyTests: XCTestCase {
    private func manifest(pages: Int, index: Int = 0, firstSequence: Int = 0) -> PendantSessionManifest {
        let contributions = (0..<pages).map { offset in
            PendantSessionPageContribution(
                identity: PendantPageIdentity(deviceID: "device", sessionID: "session", runID: "run", sequence: firstSequence + offset, pageIndex: offset),
                timestamp: UInt64(offset),
                encodedOpusBytes: []
            )
        }
        return PendantSessionManifest(index: index, contributions: contributions, openingBoundary: nil, closingBoundary: nil)
    }

    /// The bug this guards: a later sync adds pages, the content-hash archive ID changes,
    /// and the library imported the same encounter again as a longer duplicate.
    func testKeyIsStableWhenLaterPagesExtendTheEncounter() {
        XCTAssertEqual(
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 3)),
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 9))
        )
    }

    func testKeyIsStableWhenAnotherEncounterShiftsTheManifestIndex() {
        XCTAssertEqual(
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 3, index: 0)),
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 3, index: 4))
        )
    }

    func testDifferentEncountersGetDifferentKeys() {
        XCTAssertNotEqual(
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 3, firstSequence: 0)),
            PendantVaultSessionPipeline.encounterKey(for: manifest(pages: 3, firstSequence: 50))
        )
    }
}
