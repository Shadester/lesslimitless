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

final class WhisperModelDownloadTests: XCTestCase {
    func testFetchReportsRisingProgressAndReturnsTheFile() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("whisper-fetch-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: source) }
        try Data(repeating: 7, count: 5_000_000).write(to: source)

        let seen = ProgressLog()
        let file = try await WhisperModelStore.fetch(source) { seen.add($0) }
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertEqual(try Data(contentsOf: file).count, 5_000_000)
        let values = seen.values
        XCTAssertFalse(values.isEmpty, "progress was never reported")
        XCTAssertEqual(values.last, 1)
        XCTAssertEqual(values, values.sorted(), "progress went backwards")
    }

    func testFetchFailsForAMissingFile() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).bin")
        do {
            _ = try await WhisperModelStore.fetch(missing) { _ in }
            XCTFail("expected an error")
        } catch {}
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
    func add(_ value: Double) { lock.lock(); stored.append(value); lock.unlock() }
}
