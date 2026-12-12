#if canImport(AVFoundation)
import AVFoundation
import XCTest
@testable import PendantKit

final class AudioFilesTests: XCTestCase {
    func testAnM4AIsTurnedIntoA16kMonoWAVAndATempFileIsRemoved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("audiofiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Three seconds of a 440 Hz tone, stereo at 44.1 kHz, as AAC in an M4A.
        let m4a = dir.appendingPathComponent("capture.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let frames = AVAudioFrameCount(44_100 * 3)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 { for i in 0..<Int(frames) { buffer.floatChannelData![channel][i] = 0.5 * sinf(2 * .pi * 440 * Float(i) / 44_100) } }
        do {
            let file = try AVAudioFile(forWriting: m4a, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2])
            try file.write(from: buffer)
        }

        var seen: URL?
        try await AudioFiles.withPCMWAV(m4a) { wav in
            seen = wav
            let layout = try XCTUnwrap(WhisperLanguageDetector.pcm16Layout(of: Data(contentsOf: wav)))
            XCTAssertEqual(layout.sampleRate, 16_000)
            XCTAssertEqual(Double(layout.sampleCount) / 16_000, 3, accuracy: 0.15)
            let levels = try XCTUnwrap(AudioLevels.perSecond(of: wav))
            XCTAssertGreaterThan(levels[1], 100, "the tone is loud")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(seen).path))
    }

    func testSecondsAndExportRangeOfAnM4A() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("audiofiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4a = dir.appendingPathComponent("capture.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let frames = AVAudioFrameCount(44_100 * 6)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.4 * sinf(2 * .pi * 300 * Float(i) / 44_100) }
        do {
            let file = try AVAudioFile(forWriting: m4a, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
            try file.write(from: buffer)
        }
        XCTAssertEqual(try XCTUnwrap(AudioFiles.seconds(of: m4a)), 6, accuracy: 0.1)

        let piece = dir.appendingPathComponent("piece.m4a")
        try await AudioFiles.exportRange(of: m4a, from: 2, to: 5, destination: piece)
        XCTAssertEqual(try XCTUnwrap(AudioFiles.seconds(of: piece)), 3, accuracy: 0.15)
        try await AudioFiles.withPCMWAV(piece) { wav in XCTAssertNotNil(AudioLevels.perSecond(of: wav)) }
    }

    func testAWAVIsUsedAsItIs() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plain-\(UUID().uuidString).wav")
        try WhisperLanguageDetector.wavFile(pcm16: Data(count: 32_000), sampleRate: 16_000).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try await AudioFiles.withPCMWAV(url) { XCTAssertEqual($0, url) }
    }
}
#endif
