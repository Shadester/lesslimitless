import Domain
import Foundation

/// Owns the summarization prompt and response parsing so `SummaryBackend`
/// implementations stay dumb transports.
public struct MeetingSummarizer {
    private let backend: any SummaryBackend

    public init(backend: any SummaryBackend) {
        self.backend = backend
    }

    private static let basePrompt = """
    You summarize meeting and conversation transcripts. Reply with only a JSON object, no prose, no markdown fence, matching exactly this shape:
    {"title": string, "summary": string, "decisions": [string], "actionItems": [{"text": string, "owner": string or null}]}
    "title" is a short descriptive title for the recording. "summary" is a few sentences. "decisions" and "actionItems" are empty arrays when the transcript has none. "owner" is the speaker responsible for an action item, or null if unclear.
    Do not assume the gender of anyone speaking or mentioned unless the transcript says it; otherwise use neutral wording (in Swedish, "personen" or "den som talar" rather than "hon" or "han").
    Speech-to-text often produces repeated filler, stock phrases, or sung lyrics from silence, noise, or music. If most of the transcript is like that rather than real speech, say so in one sentence in "summary", leave "decisions" and "actionItems" empty, and do not invent a topic or quote the filler.
    """

    /// `language` is the BCP-47-ish code whisper reported (e.g. "sv"), or nil
    /// for recordings transcribed before language tracking existed.
    /// `notes` are the user's own notes on the recording (who is speaking, spellings, corrections); they are
    /// taken as true where they disagree with a guess from the transcript.
    static func systemPrompt(language: String?, notes: String? = nil) -> String {
        let directive = language
            .flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
            .map { "The transcript is in \($0). Write \"title\", \"summary\", \"decisions\", and \"actionItems\" in \($0)." }
            ?? "Write \"title\", \"summary\", \"decisions\", and \"actionItems\" in the same language as the transcript."
        var prompt = basePrompt + "\n" + directive
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            prompt += "\nThe user wrote these notes about the recording. Treat them as correct, and use them to settle who is speaking and how names are spelled:\n\"\"\"\n\(notes)\n\"\"\""
        }
        return prompt
    }

    public func summarize(transcript: String, language: String? = nil, notes: String? = nil) async throws -> (summary: RecordingSummary, disposition: String) {
        let completion = try await backend.complete(system: Self.systemPrompt(language: language, notes: notes), transcript: transcript)
        return (RecordingSummary.parse(completion.text), completion.disposition)
    }
}
