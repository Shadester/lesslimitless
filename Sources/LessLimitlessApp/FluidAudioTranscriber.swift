import Domain
import FluidAudio
import Foundation

/// Transcribes with Parakeet through FluidAudio, on this Mac. The first run downloads the model once.
/// It covers 25 European languages and finds the language itself, so there is no language setting.
enum FluidAudioTranscriber {
    static func transcribe(_ audioURL: URL) async throws -> [TranscriptSegment] {
        let models = try await AsrModels.downloadAndLoad(version: .ultra)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        var state = TdtDecoderState.make()
        let result = try await manager.transcribe(audioURL, decoderState: &state)
        let words = buildWordTimings(from: result.tokenTimings ?? []).map {
            TimedWord(word: $0.word, start: $0.startTime, end: $0.endTime)
        }
        return TranscriptSegment.segments(fromWords: words)
    }
}
