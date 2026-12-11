import FoundationModels
import PendantKit

/// Summaries from the language model built into macOS. Nothing leaves this Mac and nothing is downloaded, but the
/// model is small and its window is short (about 4,000 tokens for prompt, transcript and answer together), so
/// `MeetingSummarizer` cuts long recordings into parts for it.
struct AppleIntelligenceBackend: SummaryBackend {
    /// Nil when the model can be used, else what to tell the user.
    static var availability: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings."
        case .unavailable(.deviceNotEligible): return "This Mac does not support Apple Intelligence."
        case .unavailable(.modelNotReady): return "The Apple Intelligence model is still downloading."
        case .unavailable: return "Apple Intelligence is not available."
        }
    }

    var maximumInputCharacters: Int {
        var window = 4_096
        if #available(macOS 26.4, *) { window = SystemLanguageModel.default.contextSize }
        // ponytail: 1,800 tokens kept for the prompt and the answer, 2.5 characters a token (Swedish tokenizes worse
        // than English). Raise if parts come out needlessly small, lower if exceededContextWindowSize shows up.
        return max(1_000, Int(Double(window - 1_800) * 2.5))
    }

    func complete(system: String, transcript: String) async throws -> SummaryCompletion {
        if let reason = Self.availability { throw SummaryBackendError.unavailable(reason) }
        do {
            let session = LanguageModelSession(instructions: system)
            let response = try await session.respond(to: transcript, options: GenerationOptions(temperature: 0.2))
            return SummaryCompletion(text: response.content, disposition: "stayed on device")
        } catch {
            // macOS 26 throws GenerationError.exceededContextWindowSize, macOS 27 a different LanguageModelError;
            // both say so in their text, which is what is checked so one build handles both.
            let text = String(describing: error).lowercased()
            if text.contains("exceededcontextwindowsize") || text.contains("context size") || text.contains("contextsizeexceeded") {
                throw SummaryBackendError.unavailable("Too long for Apple Intelligence. Choose another summary provider in Settings.")
            }
            throw error
        }
    }
}
