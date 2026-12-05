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
}
