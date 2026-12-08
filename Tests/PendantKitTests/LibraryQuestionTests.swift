import Domain
import XCTest
@testable import PendantKit

final class LibraryQuestionTests: XCTestCase {
    private func recording(_ title: String, at: TimeInterval, line: String, summary: String? = nil) -> LibraryRecording {
        LibraryRecording(title: title, source: .systemAudio, startedAt: Date(timeIntervalSince1970: at),
                         transcriptSegments: [TranscriptSegment(startTime: 0, endTime: 5, text: line)],
                         generatedArtifacts: summary.map { [LibraryGeneratedArtifact(kind: "summary", text: $0)] } ?? [])
    }

    func testRelevantConversationComesFirstWithItsLine() {
        // "the" and "about" are in several conversations, so they weigh less than "budget".
        let food = recording("Lunch", at: 2_000, line: "the soup was good", summary: "Talked about soup")
        let work = recording("Planning", at: 1_000, line: "the budget is approved", summary: "Talked about money")
        let silent = recording("Noise", at: 3_000, line: "mm")

        let context = LibraryQuestion.context(for: "What about the budget?", in: [food, work, silent])

        XCTAssertEqual(context.picked.first?.id, work.id)
        XCTAssertTrue(context.text.contains("the budget is approved"))
        XCTAssertLessThanOrEqual(LibraryQuestion.context(for: "budget", in: [food, work], limit: 150).picked.count, 1)
    }

    func testMomentsAreTheMatchingLinesWithoutFiller() {
        let food = recording("Lunch", at: 2_000, line: "the soup was good", summary: "Talked about soup")
        let work = recording("Planning", at: 1_000, line: "the budget is approved", summary: "Talked about money")
        let other = recording("Walk", at: 500, line: "the weather", summary: "Talked about rain")

        let moments = LibraryQuestion.moments(for: "about the budget", in: [food, work, other])

        XCTAssertEqual(moments.map(\.recordingID), [work.id])
        XCTAssertEqual(moments.first?.segmentID, work.transcriptSegments[0].id)
        XCTAssertTrue(LibraryQuestion.moments(for: "submarine", in: [food, work]).isEmpty)
    }

    func testCitationsResolveToRecordingAndLine() {
        let first = recording("A", at: 0, line: "hello")
        let second = recording("B", at: 0, line: "approved")
        let time = second.clockText(atOffset: 0, seconds: false)

        let sources = LibraryQuestion.cited(in: "Yes [2] and again [2 \(time)]. Nothing at [9].", from: [first, second])

        XCTAssertEqual(sources.map(\.recordingID), [second.id])
        XCTAssertEqual(sources.first?.segmentID, second.transcriptSegments[0].id)
    }
}
