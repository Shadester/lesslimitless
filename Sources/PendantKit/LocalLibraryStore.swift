import Foundation
import Domain

public enum LocalLibraryStoreError: Error, Equatable, Sendable {
    case duplicateRecording(UUID)
    case invalidMediaRelativePath(String)
    case recordingNotFound(UUID)
    case corruptStore
}

/// A caller-rooted, actor-isolated JSON library. Media is never created or
/// moved by this store; it may only be removed when its validated relative path
/// still resolves beneath the supplied root.
public actor LocalLibraryStore {
    /// The pre-0.3 single-file format, read once by the migration.
    private struct PersistedLibrary: Codable {
        var version: Int
        var recordings: [LibraryRecording]
    }

    private let rootURL: URL
    /// One `<uuid>.json` per recording, so Macs sharing the folder through a sync service only
    /// ever collide when they edit the same recording.
    private let recordingsURL: URL
    private let legacyStoreURL: URL
    private let lockURL: URL
    /// First path component of a media path -> the folder that really holds it. Lets decoded
    /// pendant audio (a cache) live outside a library folder that a sync service copies.
    private let relocated: [String: URL]
    private var records: [UUID: LibraryRecording]
    /// Modification date of `Recordings/` when `records` was last in step with it.
    private var syncedModificationDate: Date?

    public init(rootURL: URL, relocated: [String: URL] = [:]) throws {
        let fileManager = FileManager.default
        self.relocated = relocated.mapValues { $0.standardizedFileURL }
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        self.rootURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        self.recordingsURL = self.rootURL.appendingPathComponent("Recordings", isDirectory: true)
        self.legacyStoreURL = self.rootURL.appendingPathComponent("library.json", isDirectory: false)
        self.lockURL = self.rootURL.appendingPathComponent("library.lock", isDirectory: false)
        try Self.migrateLegacyStoreIfNeeded(legacy: legacyStoreURL, into: recordingsURL, lock: lockURL)
        try fileManager.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
        self.records = try Self.loadRecords(from: recordingsURL)
        self.syncedModificationDate = Self.modificationDate(of: recordingsURL)
    }

    private static func fileURL(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    /// Splits `library.json` into per-recording files, then renames it to `library.json.migrated`
    /// (kept as a backup). Runs under the library lock so the app and the CLI cannot both do it.
    private static func migrateLegacyStoreIfNeeded(legacy: URL, into directory: URL, lock: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: legacy.path), !fileManager.fileExists(atPath: directory.path) else { return }
        let descriptor = open(lock.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        // Another process may have finished the migration while this one waited for the lock.
        guard fileManager.fileExists(atPath: legacy.path), !fileManager.fileExists(atPath: directory.path) else { return }
        let decoded: PersistedLibrary
        do { decoded = try JSONDecoder.libraryDecoder.decode(PersistedLibrary.self, from: Data(contentsOf: legacy)) }
        catch { throw LocalLibraryStoreError.corruptStore }
        guard decoded.version == 1 else { throw LocalLibraryStoreError.corruptStore }
        // Written to a temporary folder first, so a crash never leaves a half-filled `Recordings/`.
        let staging = directory.deletingLastPathComponent().appendingPathComponent("Recordings.migrating", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var seen = Set<UUID>()
        for recording in decoded.recordings {
            if let path = recording.mediaRelativePath { try validateRelativePath(path) }
            guard seen.insert(recording.id).inserted else { throw LocalLibraryStoreError.corruptStore }
            try JSONEncoder.libraryEncoder.encode(recording).write(to: fileURL(for: recording.id, in: staging), options: .atomic)
        }
        try fileManager.moveItem(at: staging, to: directory)
        try fileManager.moveItem(at: legacy, to: legacy.appendingPathExtension("migrated"))
    }

    /// Reads every `<uuid>.json`. Other names (a sync service's "conflicted copy" files) and
    /// files that do not parse yet (a download in progress) are skipped, never fatal.
    private static func loadRecords(from directory: URL) throws -> [UUID: LibraryRecording] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var loaded: [UUID: LibraryRecording] = [:]
        for name in names where name.hasSuffix(".json") {
            guard let id = UUID(uuidString: String(name.dropLast(5))),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let recording = try? JSONDecoder.libraryDecoder.decode(LibraryRecording.self, from: data),
                  recording.id == id else { continue }
            if let path = recording.mediaRelativePath { try validateRelativePath(path) }
            loaded[id] = recording
        }
        return loaded
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Another process (the CLI, the app, or a sync service) may have changed `Recordings/`. Reads
    /// pick that up; a folder that cannot be read leaves the last good state in place.
    private func refreshIfChanged() {
        let onDisk = Self.modificationDate(of: recordingsURL)
        guard onDisk != syncedModificationDate, let loaded = try? Self.loadRecords(from: recordingsURL) else { return }
        records = loaded
        syncedModificationDate = onDisk
    }

    /// Runs a mutation under an exclusive file lock, starting from what is on disk, so two
    /// processes never overwrite each other's changes. Every mutation goes through here.
    private func locked<T>(_ body: () throws -> T) throws -> T {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        records = try Self.loadRecords(from: recordingsURL)
        syncedModificationDate = Self.modificationDate(of: recordingsURL)
        return try body()
    }

    public func recordings() -> [LibraryRecording] {
        refreshIfChanged()
        return records.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func allRecordings() -> [LibraryRecording] { recordings() }

    public func recording(id: UUID) -> LibraryRecording? {
        refreshIfChanged()
        return records[id]
    }

    public func create(_ recording: LibraryRecording) throws {
        try locked {
            guard records[recording.id] == nil else { throw LocalLibraryStoreError.duplicateRecording(recording.id) }
            try applyUpsert(recording)
        }
    }

    public func upsert(_ recording: LibraryRecording) throws {
        try locked { try applyUpsert(recording) }
    }

    private func applyUpsert(_ recording: LibraryRecording) throws {
        if let path = recording.mediaRelativePath { try Self.validateRelativePath(path) }
        let old = records[recording.id]
        records[recording.id] = recording
        do {
            try persist(recording.id)
        } catch {
            if let old { records[recording.id] = old } else { records.removeValue(forKey: recording.id) }
            throw error
        }
    }

    /// Applies `change` to the latest stored copy of a recording (stamping `updatedAt`), so
    /// only the fields `change` touches are written. Prefer this over `upsert` whenever the
    /// caller's copy may be stale, for example after a long transcription or summary.
    @discardableResult
    public func update(id: UUID, _ change: (inout LibraryRecording) -> Void) throws -> LibraryRecording {
        try locked {
            guard var recording = records[id] else { throw LocalLibraryStoreError.recordingNotFound(id) }
            change(&recording)
            recording.updatedAt = Date()
            try applyUpsert(recording)
            return recording
        }
    }

    public func delete(id: UUID) throws {
        try locked { try applyDelete(id: id) }
    }

    private func applyDelete(id: UUID) throws {
        guard let recording = records[id] else { throw LocalLibraryStoreError.recordingNotFound(id) }
        var trashedURL: URL?
        var originalURL: URL?
        if let path = recording.mediaRelativePath {
            let mediaURL = try ownedMediaURL(for: path)
            if FileManager.default.fileExists(atPath: mediaURL.path) {
                let trash = rootURL.appendingPathComponent(".trash", isDirectory: true)
                    .appendingPathComponent("\(recording.id.uuidString)-\(mediaURL.lastPathComponent)")
                try FileManager.default.createDirectory(at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: mediaURL, to: trash)
                trashedURL = trash
                originalURL = mediaURL
            }
        }
        records.removeValue(forKey: id)
        do {
            try persist(id)
        } catch {
            records[id] = recording
            if let trashedURL, let originalURL, FileManager.default.fileExists(atPath: trashedURL.path) {
                try? FileManager.default.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.moveItem(at: trashedURL, to: originalURL)
            }
            throw error
        }
        if let trashedURL { try? FileManager.default.removeItem(at: trashedURL) }
        if let path = recording.mediaRelativePath, let mediaURL = try? ownedMediaURL(for: path) {
            Self.removeExportDirectory(of: mediaURL)
        }
    }

    public func delete(_ id: UUID) throws { try delete(id: id) }

    /// Permanently deletes a recording's media file but keeps the recording: transcript,
    /// summary, tasks, notes and tags stay. The record is saved first, so a failed save
    /// deletes nothing. `pendantEncounterKey` is adopted if the recording has none yet.
    public func removeMedia(id: UUID, pendantEncounterKey: String? = nil) throws {
        try locked { try applyRemoveMedia(id: id, pendantEncounterKey: pendantEncounterKey) }
    }

    private func applyRemoveMedia(id: UUID, pendantEncounterKey: String?) throws {
        guard let recording = records[id] else { throw LocalLibraryStoreError.recordingNotFound(id) }
        guard let path = recording.mediaRelativePath else { return }
        let mediaURL = try ownedMediaURL(for: path)
        var updated = recording
        updated.mediaRelativePath = nil
        updated.updatedAt = Date()
        if updated.pendantEncounterKey == nil { updated.pendantEncounterKey = pendantEncounterKey }
        records[id] = updated
        do {
            try persist(id)
        } catch {
            records[id] = recording
            throw error
        }
        try? FileManager.default.removeItem(at: mediaURL)
        Self.removeExportDirectory(of: mediaURL)
    }

    /// Pendant audio lives in `<id>.wav.export/` beside a manifest. Removing only the WAV
    /// leaves a manifest without audio, which makes every later sync fail to re-export
    /// that encounter, so the whole export folder goes. A Mac capture's folder goes for another reason: its
    /// raw segments would keep the deleted sound on disk.
    private static func removeExportDirectory(of mediaURL: URL) {
        let directory = mediaURL.deletingLastPathComponent()
        // A Mac capture keeps its raw segments and manifest beside the audio, in a folder of its own.
        let isCapture = directory.deletingLastPathComponent().lastPathComponent == "MacCapture"
        if directory.lastPathComponent.hasSuffix(".wav.export") || isCapture { try? FileManager.default.removeItem(at: directory) }
    }

    /// Returns the safe on-disk location for a recording's media, if it has one.
    public func mediaURL(for recording: LibraryRecording) throws -> URL? {
        guard let path = recording.mediaRelativePath else { return nil }
        return try ownedMediaURL(for: path)
    }

    public func search(_ query: String) -> [LibrarySearchResult] {
        refreshIfChanged()
        let queryTokens = Self.tokens(query)
        guard !queryTokens.isEmpty else { return [] }

        return records.values.compactMap { recording in
            let fields: [(LibrarySearchField, Int, [String])] = [
                (.title, 12, Self.tokens(recording.title)),
                (.notes, 6, Self.tokens(recording.notes)),
                (.tags, 9, recording.tags.flatMap(Self.tokens)),
                (.transcript, 4, recording.transcriptSegments.flatMap { Self.tokens($0.text) }),
                (.generatedArtifact, 3, recording.generatedArtifacts.flatMap { Self.tokens($0.kind) + Self.tokens($0.text) })
            ]
            var matchedFields = Set<LibrarySearchField>()
            var score = 0
            var foundTokens = Set<String>()
            for (field, weight, words) in fields {
                let matchedCount = queryTokens.reduce(into: 0) { count, token in
                    if words.contains(token) {
                        count += 1
                        foundTokens.insert(token)
                    }
                }
                if matchedCount > 0 {
                    matchedFields.insert(field)
                    score += matchedCount * weight
                }
            }
            guard foundTokens.count == queryTokens.count else { return nil }
            return LibrarySearchResult(recording: recording, score: score, matchedFields: matchedFields)
        }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.recording.updatedAt != $1.recording.updatedAt { return $0.recording.updatedAt > $1.recording.updatedAt }
            return $0.recording.id.uuidString < $1.recording.id.uuidString
        }
    }

    /// Writes (or, for a removed recording, deletes) only the file of `id`.
    private func persist(_ id: UUID) throws {
        let url = Self.fileURL(for: id, in: recordingsURL)
        if let recording = records[id] {
            try JSONEncoder.libraryEncoder.encode(recording).write(to: url, options: .atomic)
        } else {
            try FileManager.default.removeItem(at: url)
        }
        syncedModificationDate = Self.modificationDate(of: recordingsURL)
    }

    private func ownedMediaURL(for relativePath: String) throws -> URL {
        try Self.validateRelativePath(relativePath)
        var base = rootURL
        var candidate = rootURL.appendingPathComponent(relativePath, isDirectory: false).standardizedFileURL
        let parts = relativePath.split(separator: "/", maxSplits: 1)
        if parts.count == 2, let folder = relocated[String(parts[0])] {
            base = folder.resolvingSymlinksInPath()
            candidate = folder.appendingPathComponent(String(parts[1]), isDirectory: false).standardizedFileURL
        }
        let resolved = candidate.resolvingSymlinksInPath()
        guard Self.isDescendant(resolved, of: base) else {
            throw LocalLibraryStoreError.invalidMediaRelativePath(relativePath)
        }
        return candidate
    }

    private static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else {
            throw LocalLibraryStoreError.invalidMediaRelativePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LocalLibraryStoreError.invalidMediaRelativePath(path)
        }
    }

    private static func isDescendant(_ url: URL, of root: URL) -> Bool {
        let candidate = url.standardizedFileURL.pathComponents
        let base = root.standardizedFileURL.pathComponents
        return candidate.count > base.count && candidate.starts(with: base)
    }

    private static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                result.append(String(current))
                current.removeAll()
            }
        }
        if !current.isEmpty { result.append(String(current)) }
        return result
    }
}

private extension JSONEncoder {
    static var libraryEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var libraryDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
