import Foundation

public enum ActionItemState: String, Codable, CaseIterable, Sendable {
    case open
    case completed
}

public struct ActionItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var text: String
    public var owner: String?
    public var dueDate: Date?
    public var state: ActionItemState
    public let recordingID: UUID?
    /// The transcript line the item came from. A line keeps its id through cuts and merges; its time does not.
    public var sourceSegmentID: UUID?
    /// Set once the user owns the item (added or edited it): the text before the first edit.
    public var editedFrom: String?
    /// Set once it has been copied to the Reminders app, so it is not added twice.
    public var sentToReminders: Bool?

    public init(
        id: UUID = UUID(),
        text: String,
        owner: String? = nil,
        dueDate: Date? = nil,
        state: ActionItemState = .open,
        recordingID: UUID? = nil,
        sourceSegmentID: UUID? = nil,
        editedFrom: String? = nil,
        sentToReminders: Bool? = nil
    ) {
        self.id = id
        self.text = text
        self.owner = owner
        self.dueDate = dueDate
        self.state = state
        self.recordingID = recordingID
        self.sourceSegmentID = sourceSegmentID
        self.editedFrom = editedFrom
        self.sentToReminders = sentToReminders
    }

    /// Marking it also makes it the user's own, so summarizing again keeps it (and the mark).
    public mutating func markSentToReminders() {
        editedFrom = editedFrom ?? text
        sentToReminders = true
    }

    public mutating func edit(text newText: String) {
        editedFrom = editedFrom ?? text
        text = newText
    }
}

public extension [ActionItem] {
    /// The list after summarizing again: the user's own items stay, and completion carries over by text.
    // ponytail: matches exact text, so a reworded item shows up as new and a deleted one can return.
    func resummarized(with fresh: [ActionItem]) -> [ActionItem] {
        func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let owned = filter { $0.editedFrom != nil }
        let taken = Set(owned.flatMap { [key($0.text), key($0.editedFrom ?? "")] })
        let completed = Set(filter { $0.state == .completed }.map { key($0.text) })
        return owned + fresh.filter { !taken.contains(key($0.text)) }.map { item in
            var item = item
            if completed.contains(key(item.text)) { item.state = .completed }
            return item
        }
    }
}
