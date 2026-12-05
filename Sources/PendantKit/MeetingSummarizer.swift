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
    Speech-to-text often produces repeated filler, stock phrases, or sung lyrics from silence, noise, or music. If most of the transcript is like that rather than real speech, say so in one sentence in "summary", leave "decisions" and "actionItems" empty, and do not invent a topic or quote the filler.
    """

    /// `language` is the BCP-47-ish code whisper reported (e.g. "sv"), or nil
    /// for recordings transcribed before language tracking existed.
    static func systemPrompt(language: String?) -> String {
        let directive = language
            .flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
            .map { "The transcript is in \($0). Write \"title\", \"summary\", \"decisions\", and \"actionItems\" in \($0)." }
            ?? "Write \"title\", \"summary\", \"decisions\", and \"actionItems\" in the same language as the transcript."
        return basePrompt + "\n" + directive
    }

    public func summarize(transcript: String, language: String? = nil) async throws -> (summary: RecordingSummary, disposition: String) {
        let completion = try await backend.complete(system: Self.systemPrompt(language: language), transcript: transcript)
        return (RecordingSummary.parse(completion.text), completion.disposition)
    }
}
