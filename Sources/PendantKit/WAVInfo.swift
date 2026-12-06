import Foundation

public enum WAVInfo {
    /// The length of a 16-bit mono PCM WAV file in seconds, read from its header; nil for any other file.
    public static func seconds(of url: URL) -> TimeInterval? {
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe),
              let layout = WhisperLanguageDetector.pcm16Layout(of: file), layout.sampleRate > 0 else { return nil }
        return Double(layout.sampleCount) / Double(layout.sampleRate)
    }
}
