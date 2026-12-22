import Foundation
import XCTest
@testable import PendantKit

final class DeletedEncounterRegistryTests: XCTestCase {
    func testRemembersKeysAcrossReloads() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deleted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var registry = DeletedEncounterRegistry(fileURL: file)
        XCTAssertTrue(registry.keys.isEmpty)
        try registry.insert(["a", "b"])
        try registry.insert(["b", "c"])
        XCTAssertEqual(DeletedEncounterRegistry(fileURL: file).keys, ["a", "b", "c"])
    }

    func testMissingOrCorruptFileStartsEmpty() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deleted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(DeletedEncounterRegistry(fileURL: file).keys.isEmpty)
    }

    /// Two Macs add keys to one shared file; neither may drop the other's.
    func testInsertKeepsKeysAnotherMacWrote() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deleted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var first = DeletedEncounterRegistry(fileURL: file)
        var second = DeletedEncounterRegistry(fileURL: file)
        try first.insert(["a"])
        try second.insert(["b"])
        XCTAssertEqual(DeletedEncounterRegistry(fileURL: file).keys, ["a", "b"])
        first.reload()
        XCTAssertEqual(first.keys, ["a", "b"])
    }
}
