import Foundation
import XCTest
@testable import PendantKit
import Domain

final class TranscriptCleanerTests: XCTestCase {
    func testPromptNamesTheLanguageAndPassesTheNotes() {
        let prompt = TranscriptCleaner.systemPrompt(language: "sv", notes: "Erik heter Lindberg.")
        XCTAssertTrue(prompt.contains("correct Swedish"))
        XCTAssertTrue(prompt.contains("Erik heter Lindberg."))
        XCTAssertFalse(TranscriptCleaner.systemPrompt(language: nil, notes: "  ").contains("user wrote these notes"))
    }

    func testParseTakesTheTextFromTheReplyOrFallsBackToTheWholeReply() {
        XCTAssertEqual(TranscriptCleaner.parse(#"{"summary":"Hej.\n\nHur mår du?"}"#), "Hej.\n\nHur mår du?")
        XCTAssertEqual(TranscriptCleaner.parse("```json\n{\"summary\":\"Hej.\"}\n```"), "Hej.")
        XCTAssertEqual(TranscriptCleaner.parse("Bara text."), "Bara text.")
    }

    func testLongTranscriptsGoInPiecesAndComeBackInOrder() async throws {
        let backend = EchoBackend()
        let line = String(repeating: "x", count: 1_000)
        let transcript = (0..<30).map { "[00:\(String(format: "%02d", $0))] \(line)" }.joined(separator: "\n") // ~31k characters
        var progress: [Int] = []
        let result = try await TranscriptCleaner(backend: backend).clean(transcript: transcript, language: "sv", notes: nil) { done, total in
            XCTAssertEqual(total, 3)
            progress.append(done)
        }
        XCTAssertEqual(backend.pieces.count, 3)
        XCTAssertEqual(progress, [1, 2, 3])
        XCTAssertEqual(result.text.components(separatedBy: "\n\n").map { $0.prefix(3) }, ["P0:", "P1:", "P2:"])
        XCTAssertTrue(backend.pieces.joined(separator: "\n").contains("[00:00]") && backend.pieces.joined(separator: "\n").contains("[00:29]"))
    }
}

/// Answers each piece with "P<n>: …" in the JSON shape asked for.
private final class EchoBackend: SummaryBackend, @unchecked Sendable {
    private(set) var pieces: [String] = []
    func complete(system: String, transcript: String) async throws -> SummaryCompletion {
        let index = pieces.count
        pieces.append(transcript)
        return SummaryCompletion(text: #"{"summary":"P\#(index): ren text"}"#, disposition: "test")
    }
}
