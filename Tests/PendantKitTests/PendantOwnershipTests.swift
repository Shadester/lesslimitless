import Foundation
import XCTest
@testable import PendantKit

final class PendantOwnershipTests: XCTestCase {
    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ownership-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func addVaultDevice(_ name: String, in root: URL) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("RawPageVault/raw-pages/\(name)/1/1"), withIntermediateDirectories: true)
    }

    func testNewVaultUsesThePeripheralID() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let claimed = try PendantOwnership.claim(root: root, machineID: "A", name: "Mac A", peripheralID: "PERIPHERAL-A", now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(claimed.pendantID, "PERIPHERAL-A")
        XCTAssertEqual(PendantOwnership.load(root: root), claimed)
    }

    /// Pages already stored under the old CoreBluetooth ID must stay valid after the update.
    func testExistingVaultKeepsItsDeviceID() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try addVaultDevice("OLD-ID", in: root)
        let claimed = try PendantOwnership.claim(root: root, machineID: "A", name: "Mac A", peripheralID: "PERIPHERAL-A")
        XCTAssertEqual(claimed.pendantID, "OLD-ID")
    }

    /// The same pendant seen through another Mac's different Bluetooth ID keeps one ID, so its pages are duplicates.
    func testTakingOverKeepsThePendantID() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try PendantOwnership.claim(root: root, machineID: "A", name: "Mac A", peripheralID: "PERIPHERAL-A")
        let taken = try PendantOwnership.claim(root: root, machineID: "B", name: "Mac B", peripheralID: "PERIPHERAL-B")
        XCTAssertEqual(taken.pendantID, "PERIPHERAL-A")
        XCTAssertEqual(taken.ownerName, "Mac B")

        let ledger = try PendantPageLedger(rootURL: root.appendingPathComponent("RawPageVault"))
        let page = Data("page".utf8)
        let id = PendantPageIdentity(deviceID: taken.pendantID, sessionID: "1", runID: "1", sequence: 1, pageIndex: 1)
        try ledger.ingest(page, for: id)
        guard case .duplicate = try ledger.ingest(page, for: id) else { return XCTFail("same page must be a duplicate") }
    }

    func testOwnedElsewhereOnlyWhenAnotherMacOwns() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(PendantOwnership.ownedElsewhere(libraryRoot: root), "no pendant.json yet")
        try PendantOwnership.claim(root: root, machineID: ThisMac.machineID, name: "me", peripheralID: "P")
        XCTAssertFalse(PendantOwnership.ownedElsewhere(libraryRoot: root))
        try PendantOwnership.claim(root: root, machineID: "another-mac", name: "other", peripheralID: "P")
        XCTAssertTrue(PendantOwnership.ownedElsewhere(libraryRoot: root))
    }

    func testForVaultIsReadOnlyOnlyWhenAnotherMacOwns() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("RawPageVault", isDirectory: true)
        XCTAssertFalse(try PendantPageLedger.forVault(rootURL: vault).isReadOnly)
        try PendantOwnership.claim(root: root, machineID: "another-mac", name: "other", peripheralID: "P")
        XCTAssertTrue(try PendantPageLedger.forVault(rootURL: vault).isReadOnly)
    }
}
