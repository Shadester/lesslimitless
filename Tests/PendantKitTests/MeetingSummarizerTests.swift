import Foundation
import XCTest
@testable import PendantKit
import Domain

final class MeetingSummarizerTests: XCTestCase {
    func testSystemPromptNamesTheSpokenLanguage() async throws {
        let backend = CapturingSummaryBackend()
        _ = try await MeetingSummarizer(backend: backend).summarize(transcript: "hej", language: "sv")
        XCTAssertTrue(backend.capturedSystem?.contains("Swedish") ?? false)
    }

    func testSystemPromptTellsModelToSayWhenTranscriptIsNotRealSpeech() {
        let prompt = MeetingSummarizer.systemPrompt(language: nil)
        XCTAssertTrue(prompt.contains("do not invent a topic"))
        XCTAssertTrue(prompt.contains("leave \"decisions\" and \"actionItems\" empty"))
    }

    func testPromptAvoidsGuessingGenderAndPassesTheUsersNotes() async throws {
        XCTAssertTrue(MeetingSummarizer.systemPrompt(language: "sv").contains("Do not assume the gender"))
        XCTAssertFalse(MeetingSummarizer.systemPrompt(language: "sv").contains("user wrote these notes"))
        XCTAssertFalse(MeetingSummarizer.systemPrompt(language: "sv", notes: "  \n ").contains("user wrote these notes"))

        let backend = CapturingSummaryBackend()
        _ = try await MeetingSummarizer(backend: backend).summarize(transcript: "hej", language: "sv", notes: "The speaker is a man called Erik.")
        XCTAssertTrue(backend.capturedSystem?.contains("The speaker is a man called Erik.") ?? false)
        XCTAssertTrue(backend.capturedSystem?.contains("Treat them as correct") ?? false)
    }

    func testSystemPromptFallsBackToTranscriptLanguageWhenUnknown() async throws {
        let backend = CapturingSummaryBackend()
        _ = try await MeetingSummarizer(backend: backend).summarize(transcript: "hello", language: nil)
        XCTAssertTrue(backend.capturedSystem?.contains("same language as the transcript") ?? false)
    }
}

private final class CapturingSummaryBackend: SummaryBackend, @unchecked Sendable {
    private(set) var capturedSystem: String?

    func complete(system: String, transcript: String) async throws -> SummaryCompletion {
        capturedSystem = system
        return SummaryCompletion(text: #"{"summary":"ok"}"#, disposition: "test")
    }
}
