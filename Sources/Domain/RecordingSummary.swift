import Foundation

public struct ParsedActionItem: Sendable, Hashable {
    public let text: String
    public let owner: String?
    /// "YYYY-MM-DD" as the model wrote it, or nil.
    public let due: String?

    /// The time stamp of the transcript line it came from ("14:32"), as the model copied it.
    public let at: String?

    public init(text: String, owner: String? = nil, due: String? = nil, at: String? = nil) {
        self.text = text
        self.owner = owner
        self.due = due
        self.at = at
    }

    /// `due` as a date in the user's time zone; nil when absent or not a plain date.
    public var dueDate: Date? {
        guard let due else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = .current
        return formatter.date(from: due.trimmingCharacters(in: .whitespaces))
    }
}

extension ParsedActionItem: Decodable {
    private enum CodingKeys: String, CodingKey { case text, owner, due, at }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            self.init(text: text)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            text: try container.decode(String.self, forKey: .text),
            owner: try container.decodeIfPresent(String.self, forKey: .owner),
            due: try container.decodeIfPresent(String.self, forKey: .due),
            at: try container.decodeIfPresent(String.self, forKey: .at)
        )
    }
}

/// The structured result of summarizing a transcript. `parse` never throws: a
/// response that isn't valid JSON (a weak model ignoring instructions, or a
/// provider that doesn't support JSON mode) degrades to prose in `summary`
/// rather than losing the generation entirely.
public struct RecordingSummary: Sendable, Hashable {
    public var title: String?
    public var summary: String
    public var decisions: [String]
    public var actionItems: [ParsedActionItem]
    public var openQuestions: [String]

    public init(
        title: String? = nil,
        summary: String,
        decisions: [String] = [],
        actionItems: [ParsedActionItem] = [],
        openQuestions: [String] = []
    ) {
        self.title = title
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
    }

    public static func parse(_ raw: String) -> RecordingSummary {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate = extractJSONObject(from: trimmed),
              let data = candidate.data(using: .utf8),
              let dto = try? JSONDecoder().decode(DTO.self, from: data),
              let summaryText = dto.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summaryText.isEmpty
        else {
            return RecordingSummary(summary: trimmed)
        }
        let title = dto.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return RecordingSummary(
            title: (title?.isEmpty ?? true) ? nil : title,
            summary: summaryText,
            decisions: dto.decisions?.map(\.text) ?? [],
            actionItems: dto.actionItems ?? [],
            openQuestions: dto.openQuestions ?? []
        )
    }

    /// Models routinely wrap JSON in prose or a ```json fence; braces don't
    /// appear in either, so slicing first-`{` to last-`}` strips both at once.
    private static func extractJSONObject(from text: String) -> String? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        return String(text[open...close])
    }

    /// A decision as text, or as an object a model made up ({"decision": "...", "who": "..."}).
    private struct Decision: Decodable {
        let text: String
        private enum Keys: String, CodingKey { case decision, text }
        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer().decode(String.self) { text = single; return }
            let keyed = try decoder.container(keyedBy: Keys.self)
            text = try keyed.decodeIfPresent(String.self, forKey: .decision) ?? keyed.decode(String.self, forKey: .text)
        }
    }

    private struct DTO: Decodable {
        let title: String?
        let summary: String?
        let decisions: [Decision]?
        let actionItems: [ParsedActionItem]?
        let openQuestions: [String]?
    }
}
