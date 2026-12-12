#if canImport(AVFoundation)
import AVFoundation
import Foundation

/// whisper.cpp, the language sample and the level reader want 16-bit PCM WAV. Audio kept in another format (a Mac
/// capture is an M4A) is turned into one for the time it takes.
public enum AudioFiles {
    /// Runs `body` with a 16-bit PCM WAV of `url`: `url` itself when it is one, otherwise a 16 kHz mono copy made in
    /// the temporary folder and deleted afterwards.
    public static func withPCMWAV<T>(_ url: URL, _ body: (URL) async throws -> T) async throws -> T {
        if WAVInfo.seconds(of: url) != nil { return try await body(url) }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("lesslimitless-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: copy) }
        try await Task.detached(priority: .utility) { try convert(url, to: copy) }.value
        return try await body(copy)
    }

    /// The length of an audio file in seconds: a WAV from its header, anything else AVFoundation can read from the file.
    public static func seconds(of url: URL) -> TimeInterval? {
        if let wav = WAVInfo.seconds(of: url) { return wav }
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// The stretch from `start` to `end` seconds of `source`, written as an M4A at `destination`.
    public static func exportRange(of source: URL, from start: TimeInterval, to end: TimeInterval, destination: URL) async throws {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        try? FileManager.default.removeItem(at: destination)
        try await session.export(to: destination, as: .m4a)
    }

    static func convert(_ source: URL, to destination: URL, sampleRate: Double = 16_000) throws {
        let input = try AVAudioFile(forReading: source)
        let output = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatInt16, interleaved: true)
        guard let converter = AVAudioConverter(from: input.processingFormat, to: output.processingFormat),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 65_536)
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        while true {
            outBuffer.frameLength = 0
            var failure: NSError?
            let status = converter.convert(to: outBuffer, error: &failure) { _, inputStatus in
                guard input.framePosition < input.length, (try? input.read(into: inBuffer)) != nil, inBuffer.frameLength > 0 else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if let failure { throw failure }
            if outBuffer.frameLength > 0 { try output.write(from: outBuffer) }
            if status == .endOfStream { break }
            if status == .error { throw CocoaError(.fileReadCorruptFile) }
        }
    }
}
#endif
