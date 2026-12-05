import Foundation
import XCTest
@testable import PendantKit

final class WhisperLanguageDetectorTests: XCTestCase {
    func testParsesWhisperDetectionLine() {
        let output = "whisper_init...\nwhisper_full_with_state: auto-detected language: sv (p = 0.918846)\n"
        XCTAssertEqual(WhisperLanguageDetector.parseDetection(output), .init(code: "sv", probability: 0.918846))
        XCTAssertNil(WhisperLanguageDetector.parseDetection("nothing here"))
    }

    func testOnlyAConfidentSupportedLanguageIsUsed() {
        func pick(_ code: String, _ p: Double) -> String? { WhisperLanguageDetector.choose(from: .init(code: code, probability: p)) }
        XCTAssertEqual(pick("sv", 0.92), "sv")
        XCTAssertEqual(pick("en", 0.61), "en")
        XCTAssertNil(pick("en", 0.49), "an unsure answer is no better than whisper's own guess")
        XCTAssertNil(pick("da", 0.99), "not a language the app supports")
        XCTAssertNil(WhisperLanguageDetector.choose(from: nil))
    }

    func testSampleTakesTheLoudestStretchesInTimeOrder() throws {
        let rate = 16_000
        let blockSamples = rate * 5
        // 20 blocks of 5 s: quiet everywhere except blocks 3, 7, 11 and 15, which are loud, and 18, which is medium.
        var pcm = Data()
        for block in 0..<20 {
            let amplitude: Int16 = [3, 7, 11, 15].contains(block) ? 8_000 : (block == 18 ? 3_000 : 50)
            for i in 0..<blockSamples { pcm.append(contentsOf: withUnsafeBytes(of: (i % 2 == 0 ? amplitude : -amplitude).littleEndian) { Array($0) }) }
        }
        let dir = FileManager.default.temporaryDirectory
        let input = dir.appendingPathComponent("detector-in-\(UUID().uuidString).wav")
        let output = dir.appendingPathComponent("detector-out-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
        try WhisperLanguageDetector.wavFile(pcm16: pcm, sampleRate: rate).write(to: input)

        XCTAssertTrue(try WhisperLanguageDetector.writeSpeechSample(from: input, to: output, blocks: 5))
        let written = try Data(contentsOf: output)
        let layout = try XCTUnwrap(WhisperLanguageDetector.pcm16Layout(of: written))
        XCTAssertEqual(layout.sampleCount, 5 * blockSamples)
        XCTAssertEqual(layout.sampleRate, rate)
        // The five loudest blocks in time order: 3, 7, 11, 15, 18 (the medium one fills the fifth place).
        let first = written.withUnsafeBytes { Int16(littleEndian: $0.baseAddress!.advanced(by: layout.dataOffset).assumingMemoryBound(to: Int16.self).pointee) }
        XCTAssertEqual(first, 8_000)
        let last = written.withUnsafeBytes { Int16(littleEndian: $0.baseAddress!.advanced(by: layout.dataOffset + 4 * blockSamples * 2).assumingMemoryBound(to: Int16.self).pointee) }
        XCTAssertEqual(last, 3_000)
    }

    func testShortOrSilentAudioIsLeftToWhisper() throws {
        let rate = 16_000
        let dir = FileManager.default.temporaryDirectory
        let input = dir.appendingPathComponent("detector-short-\(UUID().uuidString).wav")
        let output = dir.appendingPathComponent("detector-out-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
        try WhisperLanguageDetector.wavFile(pcm16: Data(count: rate * 2 * 20), sampleRate: rate).write(to: input)
        XCTAssertFalse(try WhisperLanguageDetector.writeSpeechSample(from: input, to: output))
        try WhisperLanguageDetector.wavFile(pcm16: Data(count: rate * 2 * 300), sampleRate: rate).write(to: input)
        XCTAssertFalse(try WhisperLanguageDetector.writeSpeechSample(from: input, to: output), "silence has no language")
    }
}
