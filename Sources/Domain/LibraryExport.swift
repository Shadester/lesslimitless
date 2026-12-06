import Foundation

public extension LibraryRecording {
    /// A readable Markdown copy: title, when and where, summary, tasks, notes, and the
    /// transcript with timestamps. For pasting into notes, mail or an LLM.
    func markdown() -> String {
        var lines = ["# \(title)", ""]
        var meta = [source.displayName, startedAt.formatted(date: .abbreviated, time: .shortened)]
        if let duration { meta.append(Self.clock(duration)) }
        if !tags.isEmpty { meta.append(tags.map { "#\($0.replacingOccurrences(of: " ", with: "-"))" }.joined(separator: " ")) }
        lines += [meta.joined(separator: " · "), ""]
        if let summary = latestSummary { lines += ["## Summary", "", summary.text, ""] }
        if let clean = latestCleanText { lines += ["## Clean text", "", clean.text, ""] }
        if !decisions.isEmpty { lines += ["## Decisions", ""] + decisions.map { "- \($0)" } + [""] }
        if !actionItems.isEmpty {
            lines += ["## Action items", ""]
            lines += actionItems.map { item in
                "- [\(item.state == .completed ? "x" : " ")] \(item.text)" + (item.owner.map { " (\($0))" } ?? "")
            }
            lines.append("")
        }
        if !openQuestions.isEmpty { lines += ["## Open questions", ""] + openQuestions.map { "- \($0)" } + [""] }
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines += ["## Notes", "", notes, ""] }
        if !visibleSegments.isEmpty {
            lines += ["## Transcript", ""]
            lines += visibleSegments.map { segment in
                "**\(clockText(atOffset: segment.startTime))** " + (segment.speaker.map { "\(speakerName($0)): " } ?? "") + segment.text
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// One day's worth of recordings, for the Library list headers.
public struct LibraryDayGroup: Identifiable, Equatable, Sendable {
    public let title: String
    public let recordings: [LibraryRecording]
    public var id: String { title }

    public init(title: String, recordings: [LibraryRecording]) {
        self.title = title
        self.recordings = recordings
    }

    /// Splits an already date-sorted list into consecutive days: "Today", "Yesterday",
    /// then the weekday and date (with the year when it is not this year).
    public static func groups(
        _ recordings: [LibraryRecording], now: Date = Date(), calendar: Calendar = .current
    ) -> [LibraryDayGroup] {
        var result: [LibraryDayGroup] = []
        var currentDay: Date?
        for recording in recordings {
            let day = calendar.startOfDay(for: recording.startedAt)
            if day == currentDay, let last = result.last {
                result[result.count - 1] = LibraryDayGroup(title: last.title, recordings: last.recordings + [recording])
            } else {
                currentDay = day
                result.append(LibraryDayGroup(title: title(for: day, now: now, calendar: calendar), recordings: [recording]))
            }
        }
        return result
    }

    static func title(for day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var format = Date.FormatStyle(calendar: calendar).weekday(.wide).day().month(.wide)
        if !calendar.isDate(day, equalTo: now, toGranularity: .year) { format = format.year() }
        return day.formatted(format)
    }
}
