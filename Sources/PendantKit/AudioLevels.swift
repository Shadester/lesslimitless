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

    /// Same, kept in `cacheDirectory` under a name made from `cacheKey`, so a long recording is read once. Put the
    /// recording's audio path and size in the key: a recording that grew has a different audio file.
    public static func cachedPerSecond(of wavURL: URL, cacheKey: String, cacheDirectory: URL) -> [UInt8]? {
        let name = SHA256.hash(data: Data(cacheKey.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".levels"
        let cacheURL = cacheDirectory.appendingPathComponent(name)
        if let cached = try? Data(contentsOf: cacheURL) { return [UInt8](cached) }
        guard let levels = perSecond(of: wavURL) else { return nil }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? Data(levels).write(to: cacheURL, options: .atomic)
        return levels
    }

    static func encode(rms: Double) -> UInt8 {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms / 32768)
        return UInt8(Swift.max(0, Swift.min(255, (decibels + 60) / 60 * 255)))
    }
}
