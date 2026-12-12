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

    /// A zip like the published ones: the encoder folder, plus the `__MACOSX` entries macOS adds.
    private func makeEncoderZip(for model: WhisperModel, files: [String] = ["coremldata.bin", "weights/weight.bin"]) throws -> (zip: URL, sha256: String) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("enc-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        for name in files { try touch(work.appendingPathComponent(model.encoderFolderName).appendingPathComponent(name)) }
        try touch(work.appendingPathComponent("__MACOSX/._\(model.encoderFolderName)"))
        let zip = work.appendingPathComponent("encoder.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = work
        process.arguments = ["-q", "-r", zip.path, model.encoderFolderName, "__MACOSX"]
        try process.run()
        process.waitUntilExit()
        // The store deletes the zip it installs, so it works on a copy.
        let copy = work.appendingPathComponent("copy.zip")
        try FileManager.default.copyItem(at: zip, to: copy)
        return (copy, try WhisperModelStore.sha256(ofFileAt: copy))
    }

    func testEncoderInstallUnpacksTheFolderNextToTheModelAndLeavesNothingBehind() throws {
        let (store, dir) = try makeStore()
        let (zip, sha) = try makeEncoderZip(for: .small)
        XCTAssertFalse(store.isEncoderInstalled(.small))
        try store.installEncoder(downloadedFile: zip, as: .small, sha256: sha)
        XCTAssertTrue(store.isEncoderInstalled(.small))
        XCTAssertEqual(store.encoderURL(for: .small).lastPathComponent, "ggml-small-encoder.mlmodelc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.encoderURL(for: .small).appendingPathComponent("weights/weight.bin").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path), "the zip is deleted")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["ggml-small-encoder.mlmodelc"], "no __MACOSX and no staging folder")
    }

    func testEncoderInstallRejectsAWrongChecksumAndABrokenArchive() throws {
        let (store, dir) = try makeStore()
        let (zip, _) = try makeEncoderZip(for: .small)
        XCTAssertThrowsError(try store.installEncoder(downloadedFile: zip, as: .small)) { XCTAssertEqual($0 as? WhisperModelError, .checksumMismatch) }
        XCTAssertFalse(store.isEncoderInstalled(.small))

        let (empty, sha) = try makeEncoderZip(for: .small, files: ["notes.txt"]) // no coremldata.bin
        XCTAssertThrowsError(try store.installEncoder(downloadedFile: empty, as: .small, sha256: sha)) { XCTAssertEqual($0 as? WhisperModelError, .badEncoderArchive) }
        XCTAssertFalse(store.isEncoderInstalled(.small))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "a bad archive leaves no folder behind")
    }

    func testASecondEncoderInstallReplacesTheFirst() throws {
        let (store, _) = try makeStore()
        let first = try makeEncoderZip(for: .small, files: ["coremldata.bin", "old.bin"])
        try store.installEncoder(downloadedFile: first.zip, as: .small, sha256: first.sha256)
        let second = try makeEncoderZip(for: .small, files: ["coremldata.bin", "new.bin"])
        try store.installEncoder(downloadedFile: second.zip, as: .small, sha256: second.sha256)
        let folder = store.encoderURL(for: .small)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("old.bin").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("new.bin").path))
    }

    func testEncoderFoldersAndChecksumsAreDistinctAndNamedLikeWhisperCppExpects() {
        XCTAssertEqual(WhisperModel.large.encoderFolderName, "ggml-large-v3-turbo-encoder.mlmodelc")
        XCTAssertEqual(WhisperModel.small.encoderFolderName, "ggml-small-encoder.mlmodelc")
        XCTAssertEqual(Set(WhisperModel.allCases.map(\.encoderSHA256)).count, WhisperModel.allCases.count)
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
