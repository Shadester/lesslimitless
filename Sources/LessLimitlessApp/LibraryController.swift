import Combine
import Domain
import Foundation
import PendantKit

@MainActor
final class LibraryController: ObservableObject {
    @Published private(set) var recordings: [LibraryRecording] = []
    @Published private(set) var searchResults: [LibrarySearchResult] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var activeRecordingID: UUID?
    @Published private(set) var transcribingID: UUID?
    @Published private(set) var transcriptionQueueTotal: Int?
    @Published private(set) var transcriptionQueueCompleted = 0
    private var isProcessingQueue = false
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var reloadTask: Task<Void, Never>?

    private let rootURL: URL
    private let store: LocalLibraryStore?
    private var deletedEncounters: DeletedEncounterRegistry

    init() {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LessLimitless", isDirectory: true)
        rootURL = root
        deletedEncounters = DeletedEncounterRegistry(fileURL: root.appendingPathComponent("deleted-pendant-encounters.json"))
        do { store = try LocalLibraryStore(rootURL: root) }
        catch { store = nil; errorMessage = "Could not open the local library" }
        if store != nil { watchLibraryDirectory() }
    }

    /// Reloads when anything else (the `lesslimitless` CLI) rewrites `library.json`. The store
    /// replaces the file atomically, so a watch on the file itself would go stale; the
    /// directory sees every replacement. Our own saves trigger a harmless extra reload.
    private func watchLibraryDirectory() {
        let descriptor = open(rootURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        directoryWatcher = source
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// Where the library lives on disk, for "Show in Finder".
    var libraryFolder: URL { rootURL }

    func reload() async {
        guard let store else { return }
        recordings = await store.recordings()
    }

    func search(_ query: String) async {
        guard let store else { return }
        searchResults = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? []
            : await store.search(query)
    }

    /// Deletes a recording for good: its audio, its pendant pages in the vault, and the
    /// text. The encounter is remembered as deleted so the pendant cannot send it back.
    /// Saves only the fields the detail page edits, on top of the latest stored recording,
    /// so a stale page can never overwrite a newer transcript, summary or generated title.
    func saveEdits(of id: UUID, title: String, tags: [String], notes: String) async {
        guard let latest = recordings.first(where: { $0.id == id }),
              latest.title != title || latest.tags != tags || latest.notes != notes else { return }
        await update(id, failure: "Could not save the recording") {
            $0.title = title
            $0.tags = tags
            $0.notes = notes
        }
    }

    /// Changes only the fields `change` touches, on top of the latest stored recording, so a
    /// slow job or a stale view can't overwrite what another writer (the CLI, a sync) saved.
    @discardableResult
    private func update(_ id: UUID, failure: String, _ change: (inout LibraryRecording) -> Void) async -> Bool {
        guard let store else { return false }
        do {
            try await store.update(id: id, change)
            await reload()
            return true
        } catch {
            errorMessage = failure
            return false
        }
    }

    func delete(_ recording: LibraryRecording, encounterGapMilliseconds: UInt64 = PendantSessionAssembler.defaultEncounterGapMilliseconds) async {
        guard let store else { return }
        // Pages first: deleting the recording first and failing here would let the next
        // sync rebuild it from the vault.
        await forgetPendantData(of: [recording], encounterGapMilliseconds: encounterGapMilliseconds)
        do {
            try await store.delete(id: recording.id)
            await reload()
        } catch {
            errorMessage = "Could not delete the recording"
        }
    }

    /// Deletes only a recording's audio and its pendant pages in the vault. Transcript,
    /// summary, tasks, notes and tags stay, and later syncs leave the recording alone.
    func deleteAudio(_ recording: LibraryRecording, encounterGapMilliseconds: UInt64 = PendantSessionAssembler.defaultEncounterGapMilliseconds) async {
        guard let store, recording.mediaRelativePath != nil else { return }
        guard let keys = await purgeVaultPages(of: [recording], encounterGapMilliseconds: encounterGapMilliseconds) else {
            errorMessage = "Could not remove this recording's pendant pages, so its audio was kept"
            return
        }
        do {
            try await store.removeMedia(id: recording.id, pendantEncounterKey: keys.first)
            await reload()
        } catch {
            errorMessage = "Could not delete the audio"
        }
    }

    /// Bulk delete for the Library view's multi-select mode. Calls the store
    /// directly instead of looping `delete(_:)`, so N deletions cost one
    /// `reload()`/`@Published` update, not N.
    // ponytail: still one library.json rewrite per item inside the store;
    // fine at this size (26 KB). Batch it in LocalLibraryStore if libraries
    // ever get large.
    @discardableResult
    func deleteRecordings(ids: Set<UUID>, encounterGapMilliseconds: UInt64 = PendantSessionAssembler.defaultEncounterGapMilliseconds) async -> Int {
        guard let store else { return 0 }
        let doomed = recordings.filter { ids.contains($0.id) }
        await forgetPendantData(of: doomed, encounterGapMilliseconds: encounterGapMilliseconds)
        var count = 0
        var failures = 0
        for recording in doomed {
            do {
                try await store.delete(id: recording.id)
                count += 1
            } catch {
                failures += 1
            }
        }
        if failures > 0 {
            errorMessage = "Could not delete \(failures) recording(s)"
        }
        await reload()
        return count
    }

    private var vaultRootURL: URL { rootURL.appendingPathComponent("RawPageVault", isDirectory: true) }

    /// Permanently removes the vault pages behind pendant recordings and returns their
    /// encounter keys, or nil if the vault could not be opened or a removal failed.
    /// Recordings imported before encounter keys existed are found by their start time.
    private func purgeVaultPages(of recordings: [LibraryRecording], encounterGapMilliseconds: UInt64) async -> [String]? {
        let pendant = recordings.filter { if case .pendant = $0.source { return true } else { return false } }
        guard !pendant.isEmpty else { return [] }
        let vaultRootURL = vaultRootURL
        return await Task.detached(priority: .utility) { () -> [String]? in
            guard let pipeline = try? PendantVaultSessionPipeline(
                vaultRootURL: vaultRootURL,
                assembler: PendantSessionAssembler(encounterGapMilliseconds: encounterGapMilliseconds)
            ) else { return nil }
            var keys: [String] = []
            for recording in pendant {
                guard let key = recording.pendantEncounterKey ?? pipeline.encounterKey(startingAt: recording.startedAt) else { continue }
                do { try pipeline.removePages(forEncounterKey: key) } catch { return nil }
                keys.append(key)
            }
            return keys
        }.value
    }

    /// Removes the vault pages of deleted pendant recordings and remembers the encounters,
    /// so a sync cannot rebuild them from pages the pendant sends again.
    private func forgetPendantData(of recordings: [LibraryRecording], encounterGapMilliseconds: UInt64) async {
        let purged = await purgeVaultPages(of: recordings, encounterGapMilliseconds: encounterGapMilliseconds)
        if purged == nil { errorMessage = "Could not remove all pendant pages from the vault" }
        let keys = Set((purged ?? []) + recordings.compactMap(\.pendantEncounterKey))
        try? deletedEncounters.insert(Array(keys))
    }

    func mediaURL(for recording: LibraryRecording) async -> URL? {
        guard let store else { return nil }
        return try? await store.mediaURL(for: recording)
    }

    /// Decodes any pendant pages sitting in the raw vault into playable WAV sessions
    /// and registers ones not already in the library. Safe to call repeatedly:
    /// sessions already present (matched by their derived archive path) are skipped.
    @discardableResult
    func syncPendant(deviceName: String, encounterGapMilliseconds: UInt64 = PendantSessionAssembler.defaultEncounterGapMilliseconds) async -> Int {
        guard let store else { return 0 }
        let vaultRootURL = rootURL.appendingPathComponent("RawPageVault", isDirectory: true)
        let wavRootURL = rootURL.appendingPathComponent("PendantAudio", isDirectory: true)
        let deletedKeys = deletedEncounters.keys
        let report: PendantLibrarySyncReport
        do {
            report = try await Task.detached(priority: .utility) {
                let pipeline = try PendantVaultSessionPipeline(
                    vaultRootURL: vaultRootURL,
                    assembler: PendantSessionAssembler(encounterGapMilliseconds: encounterGapMilliseconds)
                )
                return try pipeline.exportToLibrary(wavRootURL: wavRootURL, skippingEncounterKeys: deletedKeys)
            }.value
        } catch {
            errorMessage = "Could not sync pendant pages to the library"
            return 0
        }

        var known = recordings
        var importedCount = 0
        for session in report.exportedSessions {
            let relative = "PendantAudio/\(session.archiveID).wav.export/audio.wav"
            let plausibleStart = session.earliestTimestampMilliseconds.flatMap { Self.plausibleDate(fromMilliseconds: $0) }
            let ended = session.latestTimestampMilliseconds.flatMap { Self.plausibleDate(fromMilliseconds: $0) }

            // The same encounter, imported by an earlier sync, that has since grown: its
            // audio archive has a new ID, but it is still one recording. Update it in place
            // (keeping notes, tags, title and tasks) and re-transcribe the longer audio.
            if let existing = known.recordingForPendantEncounter(keys: session.pageKeys, startedAt: plausibleStart) {
                // Audio deleted on purpose: the recording is just its text now. Leave it alone.
                if existing.mediaRelativePath == nil { continue }
                let grew = existing.mediaRelativePath != relative
                guard grew || existing.pendantEncounterKey == nil else { continue }
                do {
                    let updated = try await store.update(id: existing.id) { latest in
                        latest.pendantEncounterKey = session.encounterKey
                        if grew {
                            latest.mediaRelativePath = relative
                            latest.endedAt = ended ?? existing.endedAt
                            latest.processingState = .captured
                        }
                    }
                    if let index = known.firstIndex(where: { $0.id == existing.id }) { known[index] = updated }
                    if grew {
                        importedCount += 1
                        removeSupersededExport(existing.mediaRelativePath, keeping: known)
                    }
                } catch {
                    errorMessage = "Could not update a pendant recording in the library"
                }
                continue
            }

            guard !known.contains(where: { $0.mediaRelativePath == relative }) else { continue }
            let recording = LibraryRecording(
                title: "Pendant recording",
                source: .pendant(deviceName: deviceName),
                mediaRelativePath: relative,
                startedAt: plausibleStart ?? Date(),
                endedAt: ended,
                processingState: .captured,
                pendantEncounterKey: session.encounterKey
            )
            do {
                try await store.create(recording)
                known.append(recording)
                importedCount += 1
            } catch {
                errorMessage = "Could not register a pendant recording in the library"
            }
        }
        // One encounter failing to decode must not hide that the rest of the sync
        // succeeded, but it also must not be silently dropped.
        if !report.failedExports.isEmpty {
            errorMessage = "\(report.failedExports.count) pendant recording(s) could not be decoded and were skipped"
        }
        if importedCount > 0 { await reload() }
        return importedCount
    }

    /// Deletes the audio export a recording just moved off, unless another recording
    /// still points at it. The newer export holds the same audio plus more.
    private func removeSupersededExport(_ relativePath: String?, keeping recordings: [LibraryRecording]) {
        guard let relativePath, !recordings.contains(where: { $0.mediaRelativePath == relativePath }) else { return }
        let directory = rootURL.appendingPathComponent(relativePath).deletingLastPathComponent()
        guard directory.lastPathComponent.hasSuffix(".wav.export"), directory.deletingLastPathComponent().lastPathComponent == "PendantAudio" else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    func registerCapture(directory: URL, request: MacAudioCaptureRequest) async {
        guard let store else { return }
        let standardized = directory.standardizedFileURL
        let rootPath = rootURL.standardizedFileURL.path.hasSuffix("/") ? rootURL.standardizedFileURL.path : rootURL.standardizedFileURL.path + "/"
        guard standardized.path.hasPrefix(rootPath) else {
            errorMessage = "Capture was outside the local library root"
            return
        }
        let source: RecordingSource
        switch request.source {
        case .systemAudio: source = .systemAudio
        case .application(let application): source = .macApplication(name: application.name)
        }
        do {
            let asset = try await CaptureFinalizer.finalize(directory: standardized)
            let relative = String(asset.standardizedFileURL.path.dropFirst(rootPath.count))
            let recording = LibraryRecording(
                title: captureTitle(for: request),
                source: source,
                mediaRelativePath: relative,
                startedAt: Date(),
                endedAt: Date(),
                processingState: .captured,
                tags: ["Mac Capture"]
            )
            try await store.create(recording)
            await reload()
        } catch {
            errorMessage = "Could not finalize captured audio for the library"
        }
    }

    func transcribe(_ recording: LibraryRecording, job: LocalTranscriptionJob) async {
        guard let store, let mediaURL = await mediaURL(for: recording), !mediaURL.hasDirectoryPath else {
            errorMessage = "Transcription requires a single local audio file"
            return
        }
        do { try await store.update(id: recording.id) { $0.processingState = .processing }; await reload() }
        catch { errorMessage = "Could not queue transcription"; return }

        let configuredJob = LocalTranscriptionJob(
            executableURL: job.executableURL,
            audioURL: mediaURL,
            arguments: job.arguments.map { $0 == job.audioURL.path ? mediaURL.path : $0 },
            timeout: job.timeout,
            maximumOutputBytes: job.maximumOutputBytes,
            expectsTimestampedJSON: job.expectsTimestampedJSON
        )
        do {
            let result = try await Task.detached(priority: .utility) {
                try LocalTranscriptionEngine().transcribe(configuredJob)
            }.value
            try await store.update(id: recording.id) {
                $0.transcriptSegments = result.segments
                $0.language = result.language
                $0.processingState = .ready
            }
            await reload()
        } catch {
            if (error as? LocalLibraryStoreError) != .recordingNotFound(recording.id) {
                _ = try? await store.update(id: recording.id) { $0.processingState = .failed }
                errorMessage = "Transcription failed"
            }
            await reload()
        }
    }

    func generateSummary(_ recording: LibraryRecording, backend: any SummaryBackend) async {
        guard let store else { return }
        let transcript = recording.transcriptSegments.map { segment in
            segment.speaker.map { "\($0): \(segment.text)" } ?? segment.text
        }.joined(separator: " ")
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Transcribe this recording before generating a summary"
            return
        }
        do {
            let (parsed, disposition) = try await MeetingSummarizer(backend: backend).summarize(transcript: transcript, language: recording.language)
            var artifactText = parsed.summary
            if !parsed.decisions.isEmpty {
                let decisionsHeading = recording.language == "sv" ? "Beslut" : "Decisions"
                artifactText += "\n\n\(decisionsHeading):\n" + parsed.decisions.map { "- \($0)" }.joined(separator: "\n")
            }
            let artifact = LibraryGeneratedArtifact(kind: "summary · \(disposition)", text: artifactText)
            try await store.update(id: recording.id) { latest in
                latest.generatedArtifacts.append(artifact)
                // Re-summarizing (manual re-click, or after a re-transcribe) reruns this
                // whole method, so a naive replace would reset every item back to .open.
                // Carry over completion by matching normalized text against the previous
                // action items rather than discarding state the user already set.
                let previouslyCompleted = Set(
                    latest.actionItems.filter { $0.state == .completed }.map { Self.normalizedActionItemText($0.text) }
                )
                latest.actionItems = parsed.actionItems.map { item in
                    let state: ActionItemState = previouslyCompleted.contains(Self.normalizedActionItemText(item.text)) ? .completed : .open
                    return ActionItem(text: item.text, owner: item.owner, state: state, recordingID: latest.id)
                }
                if let title = parsed.title, latest.hasGeneratedTitle {
                    latest.title = String(title.prefix(80))
                }
            }
            await reload()
        } catch {
            // A recording deleted while the summary was running needs no error.
            if (error as? LocalLibraryStoreError) != .recordingNotFound(recording.id) {
                errorMessage = "Summary generation failed"
            }
            await reload()
        }
    }

    /// Transcribes (and optionally summarizes) every `.captured` recording serially,
    /// so a sync that imports several encounters doesn't spawn N concurrent whisper
    /// processes. Safe to call repeatedly: `transcribe(_:job:)` moves a record out of
    /// `.captured` before this loop would revisit it, and a second concurrent call is
    /// blocked by `isProcessingQueue`.
    func processPendingTranscriptions(job: LocalTranscriptionJob?, summaryBackend: (any SummaryBackend)?) async {
        guard let job, !isProcessingQueue else { return }
        isProcessingQueue = true
        transcriptionQueueTotal = recordings.count { $0.processingState == .captured && $0.mediaRelativePath != nil }
        transcriptionQueueCompleted = 0
        defer { isProcessingQueue = false; transcribingID = nil; transcriptionQueueTotal = nil }

        while let next = recordings.first(where: { $0.processingState == .captured && $0.mediaRelativePath != nil }) {
            transcribingID = next.id
            await transcribe(next, job: job)
            if let summaryBackend, let updated = recordings.first(where: { $0.id == next.id }), updated.processingState == .ready {
                await generateSummary(updated, backend: summaryBackend)
            }
            transcriptionQueueCompleted += 1
        }
    }

    /// Re-transcribes every recording with local media, regardless of its
    /// current `processingState` — unlike `processPendingTranscriptions`,
    /// which only picks up `.captured` ones. For rerunning the whole library
    /// against a new model/language setting (e.g. the English-only-to-multilingual
    /// model swap). Serial for the same reason as the queue above: one whisper
    /// process at a time. Blocked by the same `isProcessingQueue` flag so it
    /// can't run concurrently with the auto-transcribe queue.
    func retranscribeAll(job: LocalTranscriptionJob?, summaryBackend: (any SummaryBackend)?) async {
        guard let job, !isProcessingQueue else { return }
        isProcessingQueue = true
        let targets = recordings.filter { $0.mediaRelativePath != nil }
        transcriptionQueueTotal = targets.count
        transcriptionQueueCompleted = 0
        defer { isProcessingQueue = false; transcribingID = nil; transcriptionQueueTotal = nil }

        for recording in targets {
            transcribingID = recording.id
            await transcribe(recording, job: job)
            if let summaryBackend, let updated = recordings.first(where: { $0.id == recording.id }), updated.processingState == .ready {
                await generateSummary(updated, backend: summaryBackend)
            }
            transcriptionQueueCompleted += 1
        }
    }

    /// Applies `change` to the action items of the recording that owns `item`, then saves it.
    private func updateActionItems(owning item: ActionItem, _ change: (inout [ActionItem]) -> Void) async {
        guard let recordingID = item.recordingID else { return }
        await update(recordingID, failure: "Could not save the recording") { change(&$0.actionItems) }
    }

    func toggle(_ item: ActionItem) async {
        await updateActionItems(owning: item) { items in
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[index].state = item.state == .completed ? .open : .completed
        }
    }

    /// Re-summarizing a recording regenerates its items from scratch, so manual edits
    /// and deletions are lost then; only completed state is carried over (by text).
    func editActionItem(_ item: ActionItem, text: String) async {
        await updateActionItems(owning: item) { items in
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[index].text = text
        }
    }

    func deleteActionItem(_ item: ActionItem) async {
        await updateActionItems(owning: item) { $0.removeAll { $0.id == item.id } }
    }

    func clearCompletedActionItems() async {
        for recording in recordings where recording.actionItems.contains(where: { $0.state == .completed }) {
            await update(recording.id, failure: "Could not save the recording") {
                $0.actionItems.removeAll { $0.state == .completed }
            }
        }
    }

    private static func normalizedActionItemText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Pendant clocks read ~0 for pages recorded before the device was ever paired/synced.
    /// Treat anything before 2020 as an unset clock rather than showing a decades-old date.
    private static func plausibleDate(fromMilliseconds ms: UInt64) -> Date? {
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000)
        return date > Date(timeIntervalSince1970: 1_577_836_800) ? date : nil
    }

    private func captureTitle(for request: MacAudioCaptureRequest) -> String {
        switch request.source {
        case .systemAudio: "Mac audio capture"
        case .application(let application): "\(application.name) capture"
        }
    }
}
