import Foundation

/// Coarse source grouping used by filters (`pendant`, `mac`, `imported`).
public enum LibrarySourceKind: String, CaseIterable, Sendable {
    case pendant, mac, imported

    public init(_ source: RecordingSource) {
        switch source {
        case .pendant: self = .pendant
        case .macApplication, .systemAudio: self = .mac
        case .imported: self = .imported
        }
    }
}

/// Metadata filter for listing and searching. `from` is inclusive, `until` exclusive,
/// both compared against `startedAt`.
public struct LibraryFilter: Sendable {
    public var from: Date?
    public var until: Date?
    public var source: LibrarySourceKind?
    public var tag: String?

    public init(from: Date? = nil, until: Date? = nil, source: LibrarySourceKind? = nil, tag: String? = nil) {
        self.from = from
        self.until = until
        self.source = source
        self.tag = tag
    }

    public func matches(_ recording: LibraryRecording) -> Bool {
        if let from, recording.startedAt < from { return false }
        if let until, recording.startedAt >= until { return false }
        if let source, LibrarySourceKind(recording.source) != source { return false }
        if let tag, !recording.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return false }
        return true
    }
}

public enum LibraryIDError: Error, Equatable, Sendable {
    case notFound(String)
    case ambiguous(String, [UUID])
}

public extension Collection where Element == UUID {
    /// Resolves a full UUID or a unique case-insensitive prefix of its string form.
    func resolve(_ text: String) throws -> UUID {
        let wanted = text.lowercased()
        let matches = filter { $0.uuidString.lowercased().hasPrefix(wanted) }
        guard !wanted.isEmpty, let first = matches.first else { throw LibraryIDError.notFound(text) }
        guard matches.count == 1 else { throw LibraryIDError.ambiguous(text, Array(matches)) }
        return first
    }
}

public extension LibraryRecording {
    /// Segments that overlap the window `[start, end]` (seconds from the recording start).
    func transcript(from start: TimeInterval? = nil, to end: TimeInterval? = nil) -> [TranscriptSegment] {
        transcriptSegments.filter { segment in
            if let start, segment.endTime < start { return false }
            if let end, segment.startTime > end { return false }
            return true
        }
    }
}
