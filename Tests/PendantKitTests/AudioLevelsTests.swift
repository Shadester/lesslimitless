import Foundation
import XCTest
@testable import PendantKit

final class AudioLevelsTests: XCTestCase {
    func testLevelsFollowLoudnessSecondBySecondAndCoverTheLastPartialSecond() throws {
        let rate = 16_000
        var pcm = Data()
        func add(_ amplitude: Int16, samples: Int) {
            for i in 0..<samples { pcm.append(contentsOf: withUnsafeBytes(of: (i % 2 == 0 ? amplitude : -amplitude).littleEndian) { Array($0) }) }
        }
        add(0, samples: rate)          // 1 s silence
        add(8_000, samples: rate)      // 1 s loud
        add(500, samples: rate / 2)    // half a second quiet
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString)")
        let wav = dir.appendingPathComponent("a.wav")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try WhisperLanguageDetector.wavFile(pcm16: pcm, sampleRate: rate).write(to: wav)

        let levels = try XCTUnwrap(AudioLevels.perSecond(of: wav))
        XCTAssertEqual(levels.count, 3)
        XCTAssertEqual(levels[0], 0)
        XCTAssertGreaterThan(levels[1], levels[2])
        XCTAssertGreaterThan(levels[2], levels[0])
        XCTAssertEqual(Int(levels[1]), Int((20 * log10(8_000.0 / 32_768) + 60) / 60 * 255), accuracy: 1)

        // Cached: a second call returns the stored values even if the audio file is gone.
        let cache = dir.appendingPathComponent("cache")
        XCTAssertEqual(AudioLevels.cachedPerSecond(of: wav, cacheKey: "a|1", cacheDirectory: cache), levels)
        try FileManager.default.removeItem(at: wav)
        XCTAssertEqual(AudioLevels.cachedPerSecond(of: wav, cacheKey: "a|1", cacheDirectory: cache), levels)
        XCTAssertNil(AudioLevels.cachedPerSecond(of: wav, cacheKey: "other", cacheDirectory: cache))
    }

    func testNotAWavGivesNil() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(AudioLevels.perSecond(of: url))
    }
}
