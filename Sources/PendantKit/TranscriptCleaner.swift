import Domain
import Foundation

/// Rewrites a transcript as clean, readable text with the summary provider: proper sentences and paragraphs,
/// filler removed, clear mis-hearings fixed. The transcript itself is never changed.
public struct TranscriptCleaner {
    private let backend: any SummaryBackend

    public init(backend: any SummaryBackend) {
        self.backend = backend
    }

    /// Long transcripts go in pieces so each reply fits.
    static let maximumPieceCharacters = 12_000

    // The text travels in "summary" because every backend already returns that shape: the codex CLI is run with a
    // schema that requires it, and the HTTP backend asks for a JSON object.
    private static let basePrompt = """
    You turn the transcript of a spoken conversation into clean, readable written text. Each transcript line looks like "[mm:ss] Speaker 1: text" (the speaker part may be missing). Reply with only a JSON object, no prose, no markdown fence, matching exactly this shape:
    {"summary": string}
    Put the whole rewritten text in "summary", with paragraphs separated by a blank line (\\n\\n).
    Write correct, natural language in the same language as the transcript. Use proper sentences, punctuation and paragraphs. Remove filler words, false starts and stutters, and fix words that are clearly mis-heard when the context makes the right word obvious. Keep the meaning, the order, and every name, number and fact. When more than one person speaks, keep who said what as turns that start with the speaker's name and a colon. Do not summarize, shorten or add anything the speakers did not say. Leave out the timestamps. Where something is unintelligible, keep it as spoken or write [oklart] rather than guess.
    Speech-to-text also produces repeated filler, stock phrases or lyrics from noise and music. Leave those out.
    """

    static func systemPrompt(language: String?, notes: String?) -> String {
        var prompt = basePrompt
        if let name = language.flatMap({ Locale(identifier: "en").localizedString(forLanguageCode: $0) }) {
            prompt += "\nThe transcript is in \(name). Write the clean text in correct \(name)."
        }
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            prompt += "\nThe user wrote these notes about the recording. Treat them as correct, and use them to settle who is speaking and how names are spelled:\n\"\"\"\n\(notes)\n\"\"\""
        }
        return prompt
    }

    /// The clean text of `transcript` (lines from `MeetingSummarizer.transcriptText`), piece by piece.
    /// `onPiece` reports how many pieces are done out of the total.
    public func clean(
        transcript: String, language: String?, notes: String?, onPiece: (Int, Int) -> Void = { _, _ in }
    ) async throws -> (text: String, disposition: String) {
        let pieces = MeetingSummarizer.chunks(of: transcript, limit: Self.maximumPieceCharacters)
        let system = Self.systemPrompt(language: language, notes: notes)
        var texts: [String] = []
        var disposition = ""
        for (index, piece) in pieces.enumerated() {
            let completion = try await backend.complete(system: system, transcript: piece)
            texts.append(Self.parse(completion.text))
            disposition = completion.disposition
            onPiece(index + 1, pieces.count)
        }
        return (texts.filter { !$0.isEmpty }.joined(separator: "\n\n"), disposition)
    }

    /// The text in the reply's "summary", or the whole reply when it is not the JSON asked for.
    static func parse(_ raw: String) -> String {
        struct Reply: Decodable { let summary: String? }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(trimmed[open...close].utf8)),
              let text = reply.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return trimmed }
        return text
    }
}
