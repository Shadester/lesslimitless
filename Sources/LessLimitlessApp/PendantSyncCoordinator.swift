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
        if let other = client.syncsOnOtherMac { statusText = "The pendant syncs on \(other)."; return }
        statusText = nil
        phase = .reading
        let details = await client.syncStoredPages { settings.freePendantStorageAfterSync }
        await importToLibrary(client: client, library: library, settings: settings, automatic: automatic, note: " " + details)
    }

    /// Decode the vault's pages into the library without reading from the pendant first.
    func importOnly(client: PendantClient, library: LibraryController, settings: AppSettingsController) async {
        guard phase == nil else { return }
        // Only the Mac that owns the pendant imports: the import also deletes pages that belong to no recording.
        if let other = client.syncsOnOtherMac { statusText = "The pendant syncs on \(other)."; return }
        await importToLibrary(client: client, library: library, settings: settings, automatic: false, note: "")
    }

    private func importToLibrary(
        client: PendantClient, library: LibraryController, settings: AppSettingsController,
        automatic: Bool, note: String
    ) async {
        phase = .importing
        defer { Task { await client.refreshStoredPageCount() } }
        let imported = await library.syncPendant(deviceName: client.connectedName ?? "Pendant", encounterGapMilliseconds: settings.encounterGapMilliseconds)
        if let error = library.errorMessage {
            statusText = error + note
        } else {
            let result = imported > 0 ? "Synced \(imported) recording(s)." : "No new recordings to sync."
            statusText = result + note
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
