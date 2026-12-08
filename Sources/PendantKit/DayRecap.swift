import Domain
import Foundation

/// One day's recordings rolled into a short recap, written from their summaries (never the transcripts).
public struct DayRecap: Codable, Equatable, Sendable {
    public let text: String
    public let disposition: String
    /// The ids of the summaries it was written from. Once one is gone (recording deleted, or summarized again) the
    /// recap is out of date and is removed, so deleted content does not live on in it.
    public let sources: [UUID]

    private static let prompt = """
    You write a recap of one day from the summaries of the conversations recorded that day, in time order. Reply with only a JSON object, no prose, no markdown fence: {"summary": string}.
    "summary" is plain text: two or three sentences on the day, then, each only if there is something to say, short "- " bullet lists headed "Decisions", "To do" and "Still open". Merge duplicates, and leave out an open question that a later conversation answered. Never add anything the summaries do not say. Write in the language most of the summaries are in, headings included.
    """

    // ponytail: one request for the whole day; summaries are short. Chunk like MeetingSummarizer if a day overflows.
    static func input(_ recordings: [LibraryRecording]) -> String {
        recordings.sorted { $0.startedAt < $1.startedAt }.compactMap { recording in
            guard let summary = recording.latestSummary else { return nil }
            var lines = ["## \(recording.clockText(atOffset: 0, seconds: false)) \(recording.title)", summary.text]
            lines += recording.decisions.map { "Decision: \($0)" }
            lines += recording.actionItems.map { item in
                "\(item.state == .completed ? "Done" : "To do"): \(item.text)" + (item.owner.map { " (\($0))" } ?? "")
            }
            lines += recording.openQuestions.map { "Open question: \($0)" }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Nil when none of the recordings has a summary yet.
    public static func write(_ recordings: [LibraryRecording], backend: any SummaryBackend) async throws -> DayRecap? {
        let sources = recordings.compactMap(\.latestSummary?.id)
        guard !sources.isEmpty else { return nil }
        let completion = try await backend.complete(system: prompt, transcript: input(recordings))
        // The text travels in "summary" for the same reason as in TranscriptCleaner: every backend returns that key.
        return DayRecap(text: TranscriptCleaner.parse(completion.text).turns, disposition: completion.disposition, sources: sources)
    }

    private static func url(for day: Date, in directory: URL, calendar: Calendar) -> URL {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return directory.appendingPathComponent(String(format: "%04d-%02d-%02d.json", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
    }

    public static func load(for day: Date, in directory: URL, calendar: Calendar = .current) -> DayRecap? {
        guard let data = try? Data(contentsOf: url(for: day, in: directory, calendar: calendar)) else { return nil }
        return try? JSONDecoder().decode(DayRecap.self, from: data)
    }

    public func save(for day: Date, in directory: URL, calendar: Calendar = .current) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.url(for: day, in: directory, calendar: calendar), options: .atomic)
    }

    /// Removes recaps written from a summary that no recording has any more. `recordings` must be the whole library.
    public static func prune(in directory: URL, keeping recordings: [LibraryRecording]) {
        let current = Set(recordings.compactMap(\.latestSummary?.id))
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: file), let recap = try? JSONDecoder().decode(DayRecap.self, from: data),
                  !current.isSuperset(of: recap.sources) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
