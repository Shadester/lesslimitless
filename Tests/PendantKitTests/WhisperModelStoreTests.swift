import Foundation
import XCTest
@testable import PendantKit

final class WhisperModelStoreTests: XCTestCase {
    private func makeStore() throws -> (WhisperModelStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("models-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (WhisperModelStore(directory: dir), dir)
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    func testBestInstalledPrefersLargerModel() throws {
        let (store, _) = try makeStore()
        XCTAssertNil(store.bestInstalled())
        try touch(store.url(for: .small))
        XCTAssertEqual(store.bestInstalled(), .small)
        try touch(store.url(for: .large))
        try touch(store.url(for: .medium))
        XCTAssertEqual(store.bestInstalled(), .large)
    }

    func testInstallRejectsChecksumMismatchAndDeletesFile() throws {
        let (store, _) = try makeStore()
        let download = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try Data("not a model".utf8).write(to: download)
        XCTAssertThrowsError(try store.install(downloadedFile: download, as: .small)) {
            XCTAssertEqual($0 as? WhisperModelError, .checksumMismatch)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
        XCTAssertFalse(store.isInstalled(.small))
    }

    func testSHA256MatchesKnownDigest() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("h-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try WhisperModelStore.sha256(ofFileAt: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testEveryModelHasDistinctFileAndChecksum() {
        XCTAssertEqual(Set(WhisperModel.allCases.map(\.fileName)).count, WhisperModel.allCases.count)
        XCTAssertEqual(Set(WhisperModel.allCases.map(\.sha256)).count, WhisperModel.allCases.count)
    }
}
