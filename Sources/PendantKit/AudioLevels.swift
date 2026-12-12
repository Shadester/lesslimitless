import Crypto
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// How loud a recording is, second by second: what the day timeline draws inside each recording.
public enum AudioLevels {
    /// One byte per second of a 16-bit mono PCM WAV: the RMS level, 0 for silence up to 255 for full scale
    /// (60 dB range). The last, partial second counts too. Nil for any other kind of file.
    public static func perSecond(of wavURL: URL) -> [UInt8]? {
        guard let file = try? Data(contentsOf: wavURL, options: .mappedIfSafe),
              let layout = WhisperLanguageDetector.pcm16Layout(of: file), layout.sampleRate > 0 else { return nil }
        let rate = layout.sampleRate
        let seconds = (layout.sampleCount + rate - 1) / rate
        var levels = [UInt8](repeating: 0, count: seconds)
        file.withUnsafeBytes { raw in
            let samples = raw.baseAddress!.advanced(by: layout.dataOffset).assumingMemoryBound(to: Int16.self)
            #if canImport(Accelerate)
            var floats = [Float](repeating: 0, count: rate)
            #endif
            for second in 0..<seconds {
                let start = second * rate
                let count = Swift.min(rate, layout.sampleCount - start)
                var rms: Float = 0
                #if canImport(Accelerate)
                vDSP_vflt16(samples + start, 1, &floats, 1, vDSP_Length(count))
                vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
                #else
                var sum = 0.0
                for i in 0..<count { let v = Double(Int16(littleEndian: samples[start + i])); sum += v * v }
                rms = Float((sum / Double(count)).squareRoot())
                #endif
                levels[second] = encode(rms: Double(rms))
            }
        }
        return levels
    }

    /// A recording's length and levels, as the day timeline needs them.
    public struct Profile: Equatable, Sendable {
        public let seconds: TimeInterval
        public let levels: [UInt8]
    }

    /// The profile kept in `cacheDirectory` under a name made from `cacheKey`, without reading any audio. Key it by the
    /// recording's audio path: the audio of one path never changes, and a recording that grew has a new path.
    public static func cachedProfile(cacheKey: String, cacheDirectory: URL) -> Profile? {
        guard let data = try? Data(contentsOf: cacheURL(cacheKey, cacheDirectory)), data.count > 8 else { return nil }
        let bits = data.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        return Profile(seconds: Double(bitPattern: bits), levels: [UInt8](data.dropFirst(8)))
    }

    /// The cached profile, or one read from the WAV (and then kept), so a long recording is read once.
    public static func profile(of wavURL: URL, cacheKey: String, cacheDirectory: URL) -> Profile? {
        if let cached = cachedProfile(cacheKey: cacheKey, cacheDirectory: cacheDirectory) { return cached }
        guard let seconds = WAVInfo.seconds(of: wavURL), let levels = perSecond(of: wavURL) else { return nil }
        var data = Data((0..<8).map { UInt8(truncatingIfNeeded: seconds.bitPattern >> (8 * UInt64($0))) })
        data.append(contentsOf: levels)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: cacheURL(cacheKey, cacheDirectory), options: .atomic)
        return Profile(seconds: seconds, levels: levels)
    }

    private static func cacheURL(_ key: String, _ directory: URL) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".profile")
    }

    static func encode(rms: Double) -> UInt8 {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms / 32768)
        return UInt8(Swift.max(0, Swift.min(255, (decibels + 60) / 60 * 255)))
    }
}
