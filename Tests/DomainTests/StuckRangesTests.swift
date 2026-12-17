import XCTest
@testable import Domain

final class StuckRangesTests: XCTestCase {
    private func line(_ start: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(startTime: start, endTime: start + 5, text: text)
    }

    func testLoopToTheEndIsStuck() {
        let raw = [line(0, "Hello")] + (2...100).map { line(Double($0 * 5), "And...") }
        let ranges = raw.stuckRanges(cleaned: raw.collapsingHallucinatedRepeats())
        XCTAssertEqual(ranges, [40..<505])
    }

    func testSilenceIsNotStuck() {
        let raw = [line(0, "Hello"), line(600, "Back again")]
        XCTAssertEqual(raw.stuckRanges(cleaned: raw), [])
    }

    func testShortLoopIsNotStuck() {
        let raw = [line(0, "Hello")] + (2...10).map { line(Double($0 * 5), "Yes") } + [line(60, "On we go")]
        XCTAssertEqual(raw.stuckRanges(cleaned: raw.collapsingHallucinatedRepeats()), [])
    }
}
