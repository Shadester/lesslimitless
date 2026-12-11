import Domain
import FluidAudio
import Foundation

/// Finds who spoke when, on this Mac. The first run downloads the diarization models once; after that no
/// audio or text leaves the machine.
enum SpeakerDiarizer {
    /// `prints` holds one voice print (speaker embedding) per span id.
    static func diarize(_ audioURL: URL) async throws -> (spans: [SpeakerSpan], prints: [String: [Float]]) {
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels()
        let result = try await manager.process(audioURL)
        let spans = result.segments.map {
            SpeakerSpan(id: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
        return (spans, result.speakerDatabase ?? [:])
    }
}
