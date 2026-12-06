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

    // The turns travel in "summary" because every backend already returns that key: the codex CLI is run with a
    // schema that requires it, and the HTTP backend asks for a JSON object.
    private static let basePrompt = """
    You turn the transcript of a spoken conversation into clean, readable written text. Each transcript line looks like "[mm:ss] Speaker 1: text" (the speaker part may be missing). Reply with only a JSON object, no prose, no markdown fence, matching exactly this shape:
    {"title": string, "notesLabel": string, "notes": [string], "summary": string}
    "summary" is the rewritten conversation as turns, separated by a blank line (\n\n). Start each turn with the start time of its first line as m:ss (h:mm:ss after an hour), then the speaker's name and a colon, then the text, for example "0:22 Erik: Är det allergi eller något?". Join the fragmented lines of one person into whole turns; when the same person goes on after a short remark from someone else, start a new turn. If the speaker is not known, leave out the name.
    Write correct, natural language in the same language as the transcript, with proper sentences and punctuation. Remove filler words, false starts and stutters, and fix words that are clearly mis-heard when the context makes the right word obvious. Keep the meaning, the order, and every name, number and fact. Do not summarize, shorten or add anything the speakers did not say. Where something is unintelligible, write [otydligt] (in the transcript's language) instead of guessing. Speech-to-text also produces repeated filler, stock phrases or lyrics from noise and music: leave those out. If a stretch is clearly not part of the conversation (someone testing the recorder, for instance), leave it out and put one bracketed line in its place, such as "[32:42–34:16: Erik testar inspelningen. Utelämnat.]", written in the transcript's language.
    "title" is a short heading for the text, like "Samtal mellan Anders och Erik – renskrivet", in the transcript's language. "notes" are short sentences saying what you fixed or were unsure about (for example a mis-heard name you corrected, or how a name is spelled); use one spelling for each name. "notesLabel" is the word for "Notes" in the transcript's language, for example "Anmärkningar". Leave "notes" empty when there is nothing to say.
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

    /// What one reply holds: the turns, and the heading and notes the model wrote around them.
    struct Piece: Equatable {
        var title: String?
        var notesLabel: String?
        var notes: [String] = []
        var turns: String
    }

    /// The clean text of `transcript` (lines from `MeetingSummarizer.transcriptText`), piece by piece, laid out as
    /// heading, notes, a rule, then the turns. `onPiece` reports, on the main actor, how many pieces are done out of the total.
    public func clean(
        transcript: String, language: String?, notes: String?, onPiece: @MainActor (Int, Int) -> Void = { _, _ in }
    ) async throws -> (text: String, disposition: String) {
        let pieces = MeetingSummarizer.chunks(of: transcript, limit: Self.maximumPieceCharacters)
        let system = Self.systemPrompt(language: language, notes: notes)
        var replies: [Piece] = []
        var disposition = ""
        for (index, piece) in pieces.enumerated() {
            let completion = try await backend.complete(system: system, transcript: piece)
            replies.append(Self.parse(completion.text))
            disposition = completion.disposition
            await onPiece(index + 1, pieces.count) // on the main actor: the callback updates what the screen shows
        }
        return (Self.assemble(replies, language: language), disposition)
    }

    /// Heading (in capitals), the notes, a rule, then every piece's turns in order. Parts that are empty are left out.
    static func assemble(_ pieces: [Piece], language: String?) -> String {
        let turns = pieces.map(\.turns).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let notes = pieces.flatMap(\.notes).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let title = pieces.compactMap(\.title).first { !$0.isEmpty }?.uppercased(with: language.map(Locale.init(identifier:)))
        let label = pieces.compactMap(\.notesLabel).first { !$0.isEmpty } ?? "Notes"
        var head: [String] = []
        if let title { head.append(title) }
        if !notes.isEmpty { head.append("\(label): " + notes.joined(separator: " ")) }
        return head.isEmpty ? turns : head.joined(separator: "\n\n") + "\n\n---\n\n" + turns
    }

    /// The reply's fields, or the whole reply as the turns when it is not the JSON asked for.
    static func parse(_ raw: String) -> Piece {
        struct Reply: Decodable {
            let title: String?
            let notesLabel: String?
            let notes: [String]?
            let summary: String?
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(trimmed[open...close].utf8)),
              let turns = reply.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !turns.isEmpty
        else { return Piece(turns: trimmed) }
        return Piece(title: reply.title, notesLabel: reply.notesLabel, notes: reply.notes ?? [], turns: turns)
    }
}
