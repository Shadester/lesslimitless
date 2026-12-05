import Foundation

public struct ParsedActionItem: Sendable, Hashable {
    public let text: String
    public let owner: String?

    public init(text: String, owner: String? = nil) {
        self.text = text
        self.owner = owner
    }
}

extension ParsedActionItem: Decodable {
    private enum CodingKeys: String, CodingKey { case text, owner }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            self.init(text: text)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: try container.decode(String.self, forKey: .text), owner: try container.decodeIfPresent(String.self, forKey: .owner))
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

    public init(title: String? = nil, summary: String, decisions: [String] = [], actionItems: [ParsedActionItem] = []) {
        self.title = title
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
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
            decisions: dto.decisions ?? [],
            actionItems: dto.actionItems ?? []
        )
    }

    /// Models routinely wrap JSON in prose or a ```json fence; braces don't
    /// appear in either, so slicing first-`{` to last-`}` strips both at once.
    private static func extractJSONObject(from text: String) -> String? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        return String(text[open...close])
    }

    private struct DTO: Decodable {
        let title: String?
        let summary: String?
        let decisions: [String]?
        let actionItems: [ParsedActionItem]?
    }
}
