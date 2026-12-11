import XCTest
@testable import Domain

final class VoicePrintTests: XCTestCase {
    private func recording(names: [String: String], prints: [String: [Float]], guessed: Set<String> = []) -> LibraryRecording {
        LibraryRecording(title: "t", source: .systemAudio, speakerNames: names, speakerPrints: prints, guessedSpeakerLabels: guessed)
    }

    func testGuessMatchesCloseVoiceAndRejectsFarOne() {
        let people = ["Anna": [1, 0, 0] as [Float], "Bo": [0, 1, 0]]
        let guesses = VoicePrints.guessNames(prints: ["Speaker 1": [0.9, 0.1, 0], "Speaker 2": [0, 0, 1]], people: people)
        XCTAssertEqual(guesses, ["Speaker 1": "Anna"])
    }

    func testGuessNeverUsesOneNameTwice() {
        let people = ["Anna": [1, 0, 0] as [Float]]
        let guesses = VoicePrints.guessNames(prints: ["Speaker 1": [1, 0.05, 0], "Speaker 2": [1, 0.3, 0]], people: people)
        XCTAssertEqual(guesses, ["Speaker 1": "Anna"])
    }

    func testPeopleIgnoreGuessedAndUnnamedVoices() {
        let confirmed = recording(names: ["Speaker 1": "Anna"], prints: ["Speaker 1": [2, 0, 0]])
        let guessed = recording(names: ["Speaker 1": "Bo"], prints: ["Speaker 1": [0, 1, 0]], guessed: ["Speaker 1"])
        let unnamed = recording(names: [:], prints: ["Speaker 1": [0, 0, 1]])
        let people = VoicePrints.people(in: [confirmed, guessed, unnamed])
        XCTAssertEqual(Set(people.keys), ["Anna"])
        XCTAssertEqual(people["Anna"]?[0] ?? 0, 1, accuracy: 0.001)
    }

    func testLabelsForSpansFollowMostOverlap() {
        let lines = [TranscriptSegment(startTime: 0, endTime: 4, text: "a", speaker: "Speaker 2"),
                     TranscriptSegment(startTime: 4, endTime: 5, text: "b", speaker: "Speaker 1")]
        let spans = [SpeakerSpan(id: "S1", start: 0, end: 4.5), SpeakerSpan(id: "S2", start: 4.5, end: 5)]
        XCTAssertEqual(lines.labels(for: spans), ["S1": "Speaker 2", "S2": "Speaker 1"])
    }

    func testOldRecordingJSONDecodesWithoutPrints() throws {
        let original = recording(names: ["Speaker 1": "Anna"], prints: ["Speaker 1": [1, 2]], guessed: ["Speaker 1"])
        let encoded = try JSONEncoder().encode(original)
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json["speakerPrints"] = nil
        json["guessedSpeakerLabels"] = nil
        let decoded = try JSONDecoder().decode(LibraryRecording.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.speakerPrints.isEmpty)
        XCTAssertTrue(decoded.guessedSpeakerLabels.isEmpty)
    }
}
