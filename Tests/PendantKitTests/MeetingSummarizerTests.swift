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
