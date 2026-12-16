import AppKit
import Foundation
import PendantKit
@preconcurrency import UserNotifications

/// Runs a pendant sync: read pages, optionally free them, import into the library, queue
/// transcription. One place for the Sync button, the Pendant menu and automatic sync.
@MainActor
final class PendantSyncCoordinator: ObservableObject {
    enum Phase { case reading, importing }

    @Published private(set) var phase: Phase?
    @Published private(set) var statusText: String?

    var isSyncing: Bool { phase != nil }

    /// Read everything stored on the pendant, free it if the setting says so, then import.
    func sync(client: PendantClient, library: LibraryController, settings: AppSettingsController, automatic: Bool = false) async {
        guard phase == nil, client.state == .ready, !library.isCuttingConversations else { return }
        statusText = nil
        phase = .reading
        await client.readStoredPagesUntilIdle()
        var freeNote = ""
        if settings.freePendantStorageAfterSync {
            let freed = client.freeSyncedPages()
            freeNote = freed > 0 ? " Freed \(freed) pages on the pendant." : " Nothing freed on the pendant: \(client.lastFreeSkipReason ?? "unknown reason")."
        }
        await importToLibrary(client: client, library: library, settings: settings, includePageCounts: true, automatic: automatic, note: freeNote)
    }

    /// Decode the vault's pages into the library without reading from the pendant first.
    func importOnly(client: PendantClient, library: LibraryController, settings: AppSettingsController) async {
        guard phase == nil else { return }
        await importToLibrary(client: client, library: library, settings: settings, includePageCounts: false, automatic: false, note: "")
    }

    private func importToLibrary(
        client: PendantClient, library: LibraryController, settings: AppSettingsController,
        includePageCounts: Bool, automatic: Bool, note: String
    ) async {
        phase = .importing
        defer { Task { await client.refreshStoredPageCount() } }
        let imported = await library.syncPendant(deviceName: client.connectedName ?? "Pendant", encounterGapMilliseconds: settings.encounterGapMilliseconds)
        if let error = library.errorMessage {
            statusText = error
        } else {
            let result = imported > 0 ? "Synced \(imported) recording(s)." : "No new recordings to sync."
            let pages = includePageCounts && client.syncPagesReceived > 0 ? " Read \(client.syncPagesReceived) pages (\(client.syncPagesNew) new)." : ""
            let timing: String
            if includePageCounts, let rate = client.transferRate, let delay = client.averageIngestMilliseconds {
                timing = String(format: " %.1f pages/s, %.1f ms average from receipt to storage.", rate, delay)
            } else { timing = "" }
            let skipped = client.syncPagesFlagged > 0 ? " Skipped \(client.syncPagesFlagged) pages the pendant could not read." : ""
            let removed = library.removedUnusedPages > 0 ? " Removed \(library.removedUnusedPages) unused pages." : ""
            statusText = result + pages + timing + skipped + note + removed
        }
        phase = nil
        if automatic, imported > 0, !NSApplication.shared.isActive {
            notify("Pendant synced", body: "\(imported) new recording(s) added to your library.")
        }
        await library.processPendingTranscriptions(job: settings.transcriptionChoice, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil)
    }

    /// Only used for background syncs, so the permission prompt appears the first time one finds something.
    private func notify(_ title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
