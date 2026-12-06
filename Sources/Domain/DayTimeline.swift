import Foundation

/// A stretch of a recording that was recorded without a break: the pendant sends its audio in bursts, and the
/// audio file has no silence between them, so a burst has a place in the audio and a place on the clock.
public struct Burst: Equatable, Sendable {
    public let audioStart: TimeInterval
    public let audioEnd: TimeInterval
    public let wallStart: Date
    public let wallEnd: Date

    public init(audioStart: TimeInterval, audioEnd: TimeInterval, wallStart: Date, wallEnd: Date) {
        self.audioStart = audioStart
        self.audioEnd = audioEnd
        self.wallStart = wallStart
        self.wallEnd = wallEnd
    }
}

public enum RangeEdge: Sendable { case start, end }

public extension LibraryRecording {
    /// The recording's bursts, in order. A new burst starts where the clock between two pages ran more than a
    /// second ahead of the audio between them. `audioSeconds` is the length of the audio file when known.
    func bursts(audioSeconds: TimeInterval? = nil) -> [Burst] {
        guard let first = clockAnchors.first else {
            let length = audioSeconds ?? duration ?? 0
            return length > 0 ? [Burst(audioStart: 0, audioEnd: length, wallStart: startedAt, wallEnd: startedAt.addingTimeInterval(length))] : []
        }
        var result: [Burst] = []
        var start = first
        for (previous, next) in zip(clockAnchors, clockAnchors.dropFirst()) {
            let audio = next.audioOffset - previous.audioOffset
            let wall = next.wallTime.timeIntervalSince(previous.wallTime)
            if wall - audio > 1 {
                result.append(Burst(audioStart: start.audioOffset, audioEnd: next.audioOffset, wallStart: start.wallTime,
                                    wallEnd: previous.wallTime.addingTimeInterval(audio)))
                start = next
            }
        }
        let last = clockAnchors[clockAnchors.count - 1]
        let audioEnd = Swift.max(audioSeconds ?? (last.audioOffset + 1.5), last.audioOffset)
        result.append(Burst(audioStart: start.audioOffset, audioEnd: audioEnd, wallStart: start.wallTime,
                            wallEnd: last.wallTime.addingTimeInterval(audioEnd - last.audioOffset)))
        return result
    }

    /// First sound to last sound on the clock; nil when nothing is known.
    func wallSpan(audioSeconds: TimeInterval? = nil) -> DateInterval? {
        let all = bursts(audioSeconds: audioSeconds)
        guard let first = all.first, let last = all.last, last.wallEnd >= first.wallStart else { return nil }
        return DateInterval(start: first.wallStart, end: last.wallEnd)
    }

    /// The position in the audio of a time of day: the inverse of `wallClock(atOffset:)`. A time in a gap between
    /// bursts has no audio, so a start edge moves to the next burst and an end edge back to the previous one; a time
    /// before the recording clamps a start edge to the beginning and one after it clamps an end edge to the end.
    /// A range edge that falls entirely outside the recording gives nil.
    func audioOffset(atWallClock time: Date, edge: RangeEdge, audioSeconds: TimeInterval? = nil) -> TimeInterval? {
        let all = bursts(audioSeconds: audioSeconds)
        guard let first = all.first, let last = all.last else { return nil }
        if time < first.wallStart { return edge == .start ? first.audioStart : nil }
        if time > last.wallEnd { return edge == .end ? last.audioEnd : nil }
        for (index, burst) in all.enumerated() {
            if time <= burst.wallEnd { // inside this burst, or in the gap before it
                if time >= burst.wallStart { return burst.audioStart + time.timeIntervalSince(burst.wallStart) }
                return edge == .start ? burst.audioStart : all[index - 1].audioEnd
            }
        }
        return last.audioEnd
    }
}

public extension Collection where Element == LibraryRecording {
    /// Recordings whose sound overlaps the given stretch of time (a day), in order of start.
    func overlapping(_ interval: DateInterval, audioSeconds: (LibraryRecording) -> TimeInterval? = { _ in nil }) -> [LibraryRecording] {
        compactMap { recording -> (LibraryRecording, Date)? in
            guard let span = recording.wallSpan(audioSeconds: audioSeconds(recording)), span.intersection(with: interval) != nil else { return nil }
            return (recording, span.start)
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
