import FoundationModels
import Foundation
import PendantKit

/// The summary as the on-device model fills it in. Guided generation makes the shape certain, which a small
/// model writing JSON freehand does not (it closed braces early and wrote decisions as objects).
@Generable
private struct GeneratedSummary {
    @Guide(description: "A short descriptive title for the recording, in the language of the transcript")
    var title: String
    @Guide(description: "One paragraph of 5 to 7 sentences, never more, in the language of the transcript, naming the speakers. Cover the main topics in the order they came up and what was concluded. Skip small talk and side remarks. Plain prose, no lists.")
    var summary: String
    @Guide(description: "Things the speakers explicitly agreed or settled, each one short sentence in the language of the transcript, with no time stamp. Only what was clearly settled, not things proposed or discussed. Fewer is better. Empty when there are none.")
    var decisions: [String]
    @Guide(description: "Things someone clearly committed to do or was asked to do, in the language of the transcript. Fewer is better. Empty when there are none.")
    var actionItems: [GeneratedActionItem]
    @Guide(description: "Questions raised and left unresolved, each a short question in the language of the transcript. Empty when there are none.")
    var openQuestions: [String]
}

@Generable
private struct GeneratedActionItem {
    @Guide(description: "One short sentence starting with a verb, in the language of the transcript, without the owner or the time")
    var text: String
    @Guide(description: "The name of who is responsible, or an empty string when unclear")
    var owner: String
    @Guide(description: "The time stamp copied from the transcript line where it was said, like 14:32, never a date, or an empty string")
    var at: String
}

/// Summaries from the language model built into macOS. Nothing leaves this Mac and nothing is downloaded, but the
/// model is small and its window is short (about 4,000 to 8,000 tokens for prompt, transcript and answer together), so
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
        // ponytail: 2,500 tokens kept for the prompt and the answer, 2.5 characters a token (Swedish tokenizes worse
        // than English). Raise if parts come out needlessly small, lower if exceededContextWindowSize shows up.
        return max(1_000, Int(Double(window - 2_500) * 2.5))
    }

    /// The shared prompt describes JSON; here the answer goes into a fixed form instead.
    private static let formNote = "\nYour answer is filled into a form, so ignore the JSON shape above. Write every field in the language of the transcript, never in English unless the transcript is English."

    private static let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 1_500)

    func complete(system: String, transcript: String) async throws -> SummaryCompletion {
        try await guarded(system) { session in
            SummaryCompletion(text: try await session.respond(to: transcript, options: Self.options).content, disposition: "stayed on device")
        }
    }

    func completeSummary(system: String, transcript: String) async throws -> SummaryCompletion {
        try await guarded(system + Self.formNote) { session in
            let made = try await session.respond(to: transcript, generating: GeneratedSummary.self, options: Self.options).content
            return SummaryCompletion(text: Self.json(made), disposition: "stayed on device")
        }
    }

    private func guarded(_ system: String, _ work: (LanguageModelSession) async throws -> SummaryCompletion) async throws -> SummaryCompletion {
        if let reason = Self.availability { throw SummaryBackendError.unavailable(reason) }
        do {
            return try await work(LanguageModelSession(instructions: system))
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

    /// The generated summary as the JSON `RecordingSummary.parse` reads; an empty owner, date or time becomes null.
    private static func json(_ made: GeneratedSummary) -> String {
        func nullable(_ text: String) -> Any {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? NSNull() : trimmed
        }
        let object: [String: Any] = [
            "title": made.title,
            "summary": made.summary,
            "decisions": made.decisions,
            "actionItems": made.actionItems.map { ["text": $0.text, "owner": nullable($0.owner), "at": nullable($0.at)] },
            "openQuestions": made.openQuestions,
        ]
        return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
