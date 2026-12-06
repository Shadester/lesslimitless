import Crypto
import Foundation

/// A page that could not safely contribute to a session archive.
public enum PendantVaultSessionPageFailure: Equatable, Sendable {
    case failedRecord(PendantPageIdentity, reason: String)
    case rawPageUnavailable(PendantPageIdentity)
    case rawPageHashMismatch(PendantPageIdentity, expected: String, actual: String)
    case parseFailed(PendantPageIdentity, reason: String)

    public var identity: PendantPageIdentity {
        switch self {
        case .failedRecord(let identity, _), .rawPageUnavailable(let identity),
             .rawPageHashMismatch(let identity, _, _), .parseFailed(let identity, _):
            return identity
        }
    }
}

public struct PendantArchivedSession: Equatable, Sendable {
    public let manifestIndex: Int
    public let archiveID: String
    public let archive: RawOpusArchive

    public init(manifestIndex: Int, archiveID: String, archive: RawOpusArchive) {
        self.manifestIndex = manifestIndex
        self.archiveID = archiveID
        self.archive = archive
    }
}

public struct PendantSkippedEmptySession: Equatable, Sendable {
    public let manifestIndex: Int
    public let archiveID: String

    public init(manifestIndex: Int, archiveID: String) {
        self.manifestIndex = manifestIndex
        self.archiveID = archiveID
    }
}

/// One encounter that could not be decoded (corrupt packet, decoder limit, etc).
/// Reported rather than thrown so one bad encounter never blocks the rest of a sync.
public struct PendantPageAudioOffset: Equatable, Sendable {
    public let pageKey: String
    public let startSeconds: Double
    /// When the pendant stamped the page (epoch milliseconds), if it did.
    public let timestampMilliseconds: UInt64?

    public init(pageKey: String, startSeconds: Double, timestampMilliseconds: UInt64? = nil) {
        self.pageKey = pageKey
        self.startSeconds = startSeconds
        self.timestampMilliseconds = timestampMilliseconds
    }
}

public struct PendantFailedExport: Equatable, Sendable {
    public let manifestIndex: Int
    public let archiveID: String
    public let reason: String

    public init(manifestIndex: Int, archiveID: String, reason: String) {
        self.manifestIndex = manifestIndex
        self.archiveID = archiveID
        self.reason = reason
    }
}

public struct PendantLibraryExportedSession: Equatable, Sendable {
    public let manifestIndex: Int
    public let archiveID: String
    /// Identifies the encounter across syncs; unlike `archiveID` it does not change
    /// when later pages extend the encounter.
    public let encounterKey: String
    /// Keys of every page in the encounter; a recording imported earlier matches if its key is among them.
    public let pageKeys: Set<String>
    public let export: DecodedSessionExport
    public let earliestTimestampMilliseconds: UInt64?
    public let latestTimestampMilliseconds: UInt64?
    /// Where each page starts in the audio and when it was recorded: what turns an audio offset into a time of day.
    public let pageOffsets: [PendantPageAudioOffset]
    /// Pages of this encounter's bursts that could not be used (failed, missing, altered or unreadable). They are
    /// left out of the audio; the rest of their burst is kept.
    public let lostPages: Int

    public init(
        manifestIndex: Int,
        archiveID: String,
        encounterKey: String,
        pageKeys: Set<String>,
        export: DecodedSessionExport,
        earliestTimestampMilliseconds: UInt64?,
        latestTimestampMilliseconds: UInt64?,
        pageOffsets: [PendantPageAudioOffset] = [],
        lostPages: Int = 0
    ) {
        self.manifestIndex = manifestIndex
        self.archiveID = archiveID
        self.encounterKey = encounterKey
        self.pageKeys = pageKeys
        self.export = export
        self.earliestTimestampMilliseconds = earliestTimestampMilliseconds
        self.latestTimestampMilliseconds = latestTimestampMilliseconds
        self.pageOffsets = pageOffsets
        self.lostPages = lostPages
    }
}

/// The non-destructive result of loading a raw page vault and decoding its usable sessions to WAV.
public struct PendantLibrarySyncReport: Equatable, Sendable {
    public let loadedPageIdentities: [PendantPageIdentity]
    public let failedPages: [PendantVaultSessionPageFailure]
    public let diagnostics: [PendantSessionDiagnostic]
    public let exportedSessions: [PendantLibraryExportedSession]
    public let skippedEmptySessions: [PendantSkippedEmptySession]
    public let failedExports: [PendantFailedExport]

    public init(
        loadedPageIdentities: [PendantPageIdentity],
        failedPages: [PendantVaultSessionPageFailure],
        diagnostics: [PendantSessionDiagnostic],
        exportedSessions: [PendantLibraryExportedSession],
        skippedEmptySessions: [PendantSkippedEmptySession],
        failedExports: [PendantFailedExport] = []
    ) {
        self.loadedPageIdentities = loadedPageIdentities
        self.failedPages = failedPages
        self.diagnostics = diagnostics
        self.exportedSessions = exportedSessions
        self.skippedEmptySessions = skippedEmptySessions
        self.failedExports = failedExports
    }
}

/// The non-destructive result of loading a raw page vault and archiving its usable sessions.
public struct PendantVaultSessionPipelineReport: Equatable, Sendable {
    public let loadedPageIdentities: [PendantPageIdentity]
    public let failedPages: [PendantVaultSessionPageFailure]
    public let diagnostics: [PendantSessionDiagnostic]
    public let archivedSessions: [PendantArchivedSession]
    public let skippedEmptySessions: [PendantSkippedEmptySession]

    public init(
        loadedPageIdentities: [PendantPageIdentity],
        failedPages: [PendantVaultSessionPageFailure],
        diagnostics: [PendantSessionDiagnostic],
        archivedSessions: [PendantArchivedSession],
        skippedEmptySessions: [PendantSkippedEmptySession]
    ) {
        self.loadedPageIdentities = loadedPageIdentities
        self.failedPages = failedPages
        self.diagnostics = diagnostics
        self.archivedSessions = archivedSessions
        self.skippedEmptySessions = skippedEmptySessions
    }
}

/// Loads persisted raw pages, verifies them again, and creates immutable Opus archives.
/// It never acknowledges the pendant. It modifies the raw page vault only through
/// `removePages`, for a deletion the user approved.
public struct PendantVaultSessionPipeline {
    private let ledger: PendantPageLedger
    private let parser: FlashPageParser
    private let assembler: PendantSessionAssembler

    /// `assembler` carries the encounter gap: the silence after which the next page
    /// starts a new recording.
    public init(ledger: PendantPageLedger, parser: FlashPageParser, assembler: PendantSessionAssembler = PendantSessionAssembler()) {
        self.ledger = ledger
        self.parser = parser
        self.assembler = assembler
    }

    public init(ledger: PendantPageLedger) throws {
        self.init(ledger: ledger, parser: try FlashPageParser())
    }

    public init(vaultRootURL: URL, parser: FlashPageParser, assembler: PendantSessionAssembler = PendantSessionAssembler()) throws {
        self.init(ledger: try PendantPageLedger.shared(rootURL: vaultRootURL), parser: parser, assembler: assembler)
    }

    public init(vaultRootURL: URL, assembler: PendantSessionAssembler = PendantSessionAssembler()) throws {
        try self.init(vaultRootURL: vaultRootURL, parser: FlashPageParser(), assembler: assembler)
    }

    /// Builds archives below the caller-owned root. Failed ledger records are reported and excluded;
    /// received and verified records are both eligible after their raw hash is revalidated.
    public func archive(to archiveRootURL: URL) throws -> PendantVaultSessionPipelineReport {
        let loaded = loadAndAssemble()
        let archiver = try PendantSessionArchiver(rootURL: archiveRootURL)
        var archived: [PendantArchivedSession] = []
        var skipped: [PendantSkippedEmptySession] = []
        for session in loaded.assembly.sessions {
            let archiveID = try Self.archiveID(for: session, ledger: ledger)
            do {
                let archive = try archiver.archive(session, sessionID: archiveID)
                archived.append(PendantArchivedSession(manifestIndex: session.index, archiveID: archiveID, archive: archive))
            } catch PendantSessionArchiveError.emptyEligibleOpus {
                skipped.append(PendantSkippedEmptySession(manifestIndex: session.index, archiveID: archiveID))
            }
        }
        return PendantVaultSessionPipelineReport(
            loadedPageIdentities: loaded.pages.map(\.identity),
            failedPages: loaded.failures,
            diagnostics: loaded.assembly.diagnostics,
            archivedSessions: archived,
            skippedEmptySessions: skipped
        )
    }

    /// Decodes archives below the caller-owned root into playable WAV sessions, ready for library import.
    public func exportToLibrary(wavRootURL: URL, skippingEncounterKeys: Set<String> = []) throws -> PendantLibrarySyncReport {
        let loaded = loadAndAssemble()
        let exporter = try DecodedSessionExporter(rootURL: wavRootURL)
        var exported: [PendantLibraryExportedSession] = []
        var skipped: [PendantSkippedEmptySession] = []
        var failed: [PendantFailedExport] = []
        var lostByBurst: [GroupKey: Int] = [:]
        for failure in loaded.failures { lostByBurst[GroupKey(failure.identity), default: 0] += 1 }
        for session in loaded.assembly.sessions {
            // Encounters the user deleted must not be decoded again from pages the pendant re-sent.
            if !skippingEncounterKeys.isDisjoint(with: Self.pageKeys(for: session)) { continue }
            let archiveID = try Self.archiveID(for: session, ledger: ledger)
            do {
                let export = try exporter.export(session, sessionID: archiveID)
                let timestamps = session.contributions.compactMap(\.timestamp)
                exported.append(PendantLibraryExportedSession(
                    manifestIndex: session.index,
                    archiveID: archiveID,
                    encounterKey: Self.encounterKey(for: session),
                    pageKeys: Self.pageKeys(for: session),
                    export: export,
                    earliestTimestampMilliseconds: timestamps.min(),
                    latestTimestampMilliseconds: timestamps.max(),
                    pageOffsets: Self.audioOffsets(of: session),
                    lostPages: Set(session.contributions.map { GroupKey($0.identity) }).reduce(0) { $0 + (lostByBurst[$1] ?? 0) }
                ))
            } catch DecodedSessionExporterError.noPackets {
                skipped.append(PendantSkippedEmptySession(manifestIndex: session.index, archiveID: archiveID))
            } catch {
                // One encounter failing to decode (corrupt packet, decoder limit) must
                // not block every other encounter in the sync.
                failed.append(PendantFailedExport(manifestIndex: session.index, archiveID: archiveID, reason: String(describing: error)))
            }
        }
        return PendantLibrarySyncReport(
            loadedPageIdentities: loaded.pages.map(\.identity),
            failedPages: loaded.failures,
            diagnostics: loaded.assembly.diagnostics,
            exportedSessions: exported,
            skippedEmptySessions: skipped,
            failedExports: failed
        )
    }

    private struct LoadedPages {
        let pages: [PendantSessionPage]
        let failures: [PendantVaultSessionPageFailure]
        let assembly: PendantSessionAssembly
    }

    private func loadAndAssemble() -> LoadedPages {
        var loaded: [PendantSessionPage] = []
        var failures: [PendantVaultSessionPageFailure] = []

        for record in ledger.records {
            let identity = record.identity
            if record.state == .failed {
                let reason: String
                if case .failed(let value) = record.verification {
                    reason = value
                } else {
                    reason = "ledger record is failed"
                }
                failures.append(.failedRecord(identity, reason: reason))
                continue
            }

            let rawPage: Data
            do {
                rawPage = try Data(contentsOf: ledger.rawPageURL(for: identity))
            } catch {
                failures.append(.rawPageUnavailable(identity))
                continue
            }
            let actualHash = PendantPageLedger.sha256Hex(rawPage)
            guard actualHash == record.rawPageHash else {
                failures.append(.rawPageHashMismatch(identity, expected: record.rawPageHash, actual: actualHash))
                continue
            }
            do {
                loaded.append(PendantSessionPage(identity: identity, summary: try parser.decode(rawPage)))
            } catch {
                failures.append(.parseFailed(identity, reason: String(describing: error)))
            }
        }

        let assembly = assembler.assemble(loaded)
        return LoadedPages(pages: loaded, failures: failures, assembly: assembly)
    }

    /// A safe archive name derived from every source page identity and raw hash.
    /// A later sync that adds pages receives a different immutable archive ID.
    public static func archiveID(deviceID: String, sessionID: String, runID: String, manifestIndex: Int) -> String {
        let source = "\(deviceID)\u{1F}\(sessionID)\u{1F}\(runID)\u{1F}\(manifestIndex)"
        let hash = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return "pendant-\(hash.prefix(24))"
    }

    /// The key of the vault encounter whose first page was recorded at `date`: how a
    /// recording imported before encounter keys existed finds its pages.
    public func encounterKey(startingAt date: Date) -> String? {
        timestampSessions().first { session in
            guard let first = session.contributions.compactMap(\.timestamp).min() else { return false }
            return Date(timeIntervalSince1970: Double(first) / 1_000) == date
        }.map(Self.encounterKey(for:))
    }

    /// Permanently removes every vault page of one encounter. Only for an explicit,
    /// user-approved deletion; see `PendantPageLedger.remove`. Returns the pages removed.
    @discardableResult
    public func removePages(forEncounterKey key: String) throws -> Int {
        try removePages(forEncounterKeys: [key])
    }

    /// Removes the pages of every encounter that any of `keys` belongs to, working out the encounters once.
    @discardableResult
    public func removePages(forEncounterKeys keys: [String]) throws -> Int {
        let wanted = Set(keys)
        let identities = timestampSessions()
            .filter { !wanted.isDisjoint(with: Self.pageKeys(for: $0)) }
            .flatMap { $0.contributions.map(\.identity) }
        guard !identities.isEmpty else { return 0 }
        // A page that could not be used belongs to no encounter, so it would stay behind once the rest of its burst
        // is gone. Take it too, unless other usable pages of that burst remain.
        let removing = Set(identities)
        let all = ledger.records
        let stillUsable = Set(all.filter { !removing.contains($0.identity) && $0.state != .failed }.map { GroupKey($0.identity) })
        let leftovers = all.filter { record in
            !removing.contains(record.identity) && removing.contains { GroupKey($0) == GroupKey(record.identity) } && !stillUsable.contains(GroupKey(record.identity))
        }.map(\.identity)
        return try ledger.remove(identities + leftovers)
    }

    /// The encounters as the assembler cuts them, built from page timestamps alone (no audio). Much
    /// cheaper than `loadAndAssemble` for questions about which pages belong together. A page that failed, or
    /// whose file is gone, is left out on its own, as in `loadAndAssemble`; the rest of its burst stays.
    private func timestampSessions() -> [PendantSessionManifest] {
        let usable = ledger.records.filter { record in
            record.state != .failed && ((try? ledger.rawPageURL(for: record.identity)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }
        let timestamps = PendantPageIndex.timestamps(for: usable, ledger: ledger, parser: parser)
        let pages = usable.map {
            PendantSessionPage(identity: $0.identity, summary: FlashPageSummary(timestamp: timestamps[$0.identity], bootUptime: nil, chunks: []))
        }
        return assembler.assemble(pages).sessions
    }

    /// The key of the first page of the encounter that `key` belongs to, as the assembler cuts it now.
    /// A join is stored against this page, because it is the one that follows the cut.
    public func currentEncounterKey(for key: String) -> String? {
        timestampSessions().first(where: { Self.pageKeys(for: $0).contains(key) }).map(Self.encounterKey(for:))
    }

    /// Where each page's audio starts inside its encounter's audio, in seconds. The encounter's audio is
    /// its pages' Opus packets joined end to end, so an offset is the sum of the packet lengths before it.
    /// Pages with no audio are left out.
    public func pageAudioOffsets(forEncounterKey key: String) -> [PendantPageAudioOffset] {
        guard let session = loadAndAssemble().assembly.sessions.first(where: { Self.pageKeys(for: $0).contains(key) }) else { return [] }
        return Self.audioOffsets(of: session)
    }

    /// Every encounter in the vault with its page keys and its pages' audio offsets, from one load of the vault.
    public func allEncounterPageOffsets() -> [(pageKeys: Set<String>, offsets: [PendantPageAudioOffset])] {
        loadAndAssemble().assembly.sessions.map { (Self.pageKeys(for: $0), Self.audioOffsets(of: $0)) }
    }

    static func audioOffsets(of session: PendantSessionManifest) -> [PendantPageAudioOffset] {
        var samples = 0
        var offsets: [PendantPageAudioOffset] = []
        for contribution in session.contributions {
            let counts = contribution.encodedOpusBytes.compactMap(OpusDecoder.sampleCount(of:))
            guard !counts.isEmpty else { continue }
            offsets.append(PendantPageAudioOffset(
                pageKey: Self.pageKey(for: contribution.identity),
                startSeconds: Double(samples) / Double(OpusDecoder.sampleRate),
                timestampMilliseconds: contribution.timestamp
            ))
            samples += counts.reduce(0, +)
        }
        return offsets
    }

    /// Names one page. An encounter is recognised across syncs by any of its page keys, so
    /// pages that turn up later, even earlier ones, never make it look like a new encounter.
    static func pageKey(for identity: PendantPageIdentity) -> String { identity.stableKey }

    /// The key stored on a recording: its first page, as of the sync that imported it.
    static func encounterKey(for session: PendantSessionManifest) -> String {
        session.contributions.first.map { pageKey(for: $0.identity) } ?? "empty-\(session.index)"
    }

    static func pageKeys(for session: PendantSessionManifest) -> Set<String> {
        Set(session.contributions.map { pageKey(for: $0.identity) })
    }

    private static func archiveID(for session: PendantSessionManifest, ledger: PendantPageLedger) throws -> String {
        let source = try session.contributions.map { contribution -> String in
            guard let record = ledger.record(for: contribution.identity) else {
                throw PendantPageLedgerError.missingPage(contribution.identity)
            }
            let identity = contribution.identity
            return "\(identity.deviceID)\u{1F}\(identity.sessionID)\u{1F}\(identity.runID)\u{1F}\(identity.sequence)\u{1F}\(identity.pageIndex)\u{1F}\(record.rawPageHash)"
        }.joined(separator: "\u{1E}")
        let hash = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return "pendant-\(hash.prefix(24))"
    }

    private struct GroupKey: Hashable {
        let deviceID: String
        let sessionID: String
        let runID: String

        init(_ identity: PendantPageIdentity) {
            deviceID = identity.deviceID
            sessionID = identity.sessionID
            runID = identity.runID
        }
    }
}
