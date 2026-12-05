import Domain
import FluidAudio
import Foundation

/// Finds who spoke when, on this Mac. The first run downloads the diarization models once; after that no
/// audio or text leaves the machine.
enum SpeakerDiarizer {
    static func spans(in audioURL: URL) async throws -> [SpeakerSpan] {
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels()
        let result = try await manager.process(audioURL)
        return result.segments.map {
            SpeakerSpan(id: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
    }
}
