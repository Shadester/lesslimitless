import Domain
import XCTest
@testable import PendantKit

private struct StubBackend: SummaryBackend {
    func complete(system: String, transcript: String) async throws -> SummaryCompletion {
        SummaryCompletion(text: #"{"summary":"A quiet day."}"#, disposition: "stayed on device")
    }
}

final class DayRecapTests: XCTestCase {
    func testRecapIsSavedAndRemovedWhenASourceSummaryIsGone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let day = Date()
        let summarized = LibraryRecording(title: "Lunch", source: .systemAudio, startedAt: day,
                                          generatedArtifacts: [LibraryGeneratedArtifact(kind: "summary", text: "Talked about food")])
        let bare = LibraryRecording(title: "Silence", source: .systemAudio, startedAt: day)

        let written = try await DayRecap.write([summarized, bare], backend: StubBackend())
        let recap = try XCTUnwrap(written)
        XCTAssertEqual(recap.text, "A quiet day.")
        XCTAssertFalse(DayRecap.input([summarized, bare]).contains("Silence"))
        try recap.save(for: day, in: directory)

        DayRecap.prune(in: directory, keeping: [summarized, bare])
        XCTAssertEqual(DayRecap.load(for: day, in: directory), recap)
        DayRecap.prune(in: directory, keeping: [bare])
        XCTAssertNil(DayRecap.load(for: day, in: directory))
    }

    func testNothingIsSentWithoutASummary() async throws {
        let recap = try await DayRecap.write([LibraryRecording(title: "x", source: .systemAudio, startedAt: Date())], backend: StubBackend())
        XCTAssertNil(recap)
    }
}
