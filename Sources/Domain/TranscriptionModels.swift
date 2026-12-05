import Foundation

/// Drives the Settings "Spoken language" picker and the whisper `-l` flag.
public enum TranscriptionLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto, swedish, english

    public var id: Self { self }

    public var whisperCode: String {
        switch self {
        case .auto: "auto"
        case .swedish: "sv"
        case .english: "en"
        }
    }

    public var label: String {
        switch self {
        case .auto: "Auto-detect"
        case .swedish: "Svenska"
        case .english: "English"
        }
    }
}

/// Which program turns audio into text.
public enum TranscriptionEngine: String, CaseIterable, Identifiable, Sendable, Codable {
    case whisper, fluidAudio

    public var id: Self { self }

    public var label: String {
        switch self {
        case .whisper: "whisper.cpp"
        case .fluidAudio: "FluidAudio (Parakeet)"
        }
    }
}

/// A local executable transcription request. `arguments` are passed directly to
/// `Process`; no shell, command string, or network endpoint is involved.
public struct LocalTranscriptionJob: Sendable, Equatable {
    public let executableURL: URL
    public let audioURL: URL
    public let arguments: [String]
    public let timeout: TimeInterval
    public let maximumOutputBytes: Int
    public let expectsTimestampedJSON: Bool
    /// `.fluidAudio` jobs run in the app, not through `executableURL`, which is then unused.
    public let engine: TranscriptionEngine

    public init(
        executableURL: URL,
        audioURL: URL,
        arguments: [String],
        timeout: TimeInterval = 300,
        maximumOutputBytes: Int = 1_048_576,
        expectsTimestampedJSON: Bool = true,
        engine: TranscriptionEngine = .whisper
    ) {
        self.executableURL = executableURL
        self.audioURL = audioURL
        self.arguments = arguments
        self.timeout = timeout
        self.maximumOutputBytes = maximumOutputBytes
        self.expectsTimestampedJSON = expectsTimestampedJSON
        self.engine = engine
    }

    /// A request for the in-app FluidAudio engine; the audio is filled in per recording.
    public static var fluidAudio: LocalTranscriptionJob {
        LocalTranscriptionJob(executableURL: URL(fileURLWithPath: "/"), audioURL: URL(fileURLWithPath: "/placeholder.wav"), arguments: [], engine: .fluidAudio)
    }

    /// Arguments for a whisper.cpp-compatible command line.
    public static func whisperCPP(
        executableURL: URL,
        modelURL: URL,
        audioURL: URL,
        vadModelURL: URL? = nil,
        additionalArguments: [String] = [],
        // Pendant recordings run up to ~20 minutes; whisper.cpp on the small/medium
        // models processes well under real-time on Apple Silicon, but 300s cut off
        // real in-progress transcriptions of longer recordings (confirmed: three
        // ~11-18 minute recordings failed on exactly this during a bulk re-transcribe).
        timeout: TimeInterval = 1800,
        maximumOutputBytes: Int = 1_048_576
    ) -> LocalTranscriptionJob {
        // -mc 0: don't carry previous segment's decoded text as context for the
        // next segment. Without this, one hallucinated token (e.g. a music note)
        // self-reinforces: it primes the next segment's decode, which repeats it,
        // which primes the next... producing long runs of one repeated token
        // instead of transcribing real speech that follows.
        var arguments = ["-m", modelURL.path, "-f", audioURL.path, "-oj", "-mc", "0"]
        if let vadModelURL {
            // Skip decoding windows VAD says aren't speech at all, rather than
            // force a decode of ambient/near-silent audio. Without this, whisper's
            // decoder can lock onto a plausible-sounding phrase on a quiet stretch
            // and repeat it for the rest of that window — a different failure mode
            // than the context-carryover loop -mc 0 fixes above, since it happens
            // within a single segment's decode rather than across segments.
            arguments += ["--vad", "-vm", vadModelURL.path]
        }
        return LocalTranscriptionJob(
            executableURL: executableURL,
            audioURL: audioURL,
            arguments: arguments + additionalArguments,
            timeout: timeout,
            maximumOutputBytes: maximumOutputBytes,
            expectsTimestampedJSON: true
        )
    }
}

public struct LocalTranscriptionProvenance: Sendable, Equatable {
    public let executableURL: URL
    public let audioURL: URL
    public let arguments: [String]
    public let exitStatus: Int32
    public let stdoutWasTruncated: Bool
    public let stderrWasTruncated: Bool

    public init(executableURL: URL, audioURL: URL, arguments: [String], exitStatus: Int32, stdoutWasTruncated: Bool, stderrWasTruncated: Bool) {
        self.executableURL = executableURL
        self.audioURL = audioURL
        self.arguments = arguments
        self.exitStatus = exitStatus
        self.stdoutWasTruncated = stdoutWasTruncated
        self.stderrWasTruncated = stderrWasTruncated
    }
}

public struct LocalTranscriptionResult: Sendable, Equatable {
    public let text: String
    public let segments: [TranscriptSegment]
    public let language: String?
    public let provenance: LocalTranscriptionProvenance

    public init(text: String, segments: [TranscriptSegment], language: String?, provenance: LocalTranscriptionProvenance) {
        self.text = text
        self.segments = segments
        self.language = language
        self.provenance = provenance
    }
}
