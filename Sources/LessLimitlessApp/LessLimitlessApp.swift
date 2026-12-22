import PendantKit
import Sparkle
import SwiftUI

@main
struct LessLimitlessApp: App {
    @StateObject private var pendantClient = PendantClient()
    @StateObject private var library = LibraryController()
    @StateObject private var settings = AppSettingsController()
    @StateObject private var navigation = AppNavigation()
    @StateObject private var sync = PendantSyncCoordinator()
    /// App-wide, so a recording goes on when its page is left.
    @StateObject private var capture = MacAudioCaptureService()
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        WindowGroup {
            AppShellView()
                .environmentObject(pendantClient)
                .environmentObject(library)
                .environmentObject(settings)
                .environmentObject(navigation)
                .environmentObject(sync)
                .environmentObject(capture)
                .task {
                    capture.onRecordingFinished = { [library, settings] directory in
                        guard await library.registerCapture(directory: directory) else { return false }
                        // Not awaited: the capture is saved, transcription can take a long time.
                        Task { await library.processPendingTranscriptions(job: settings.transcriptionChoice, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil) }
                        return true
                    }
                    await capture.recoverPending(under: library.libraryFolder.appendingPathComponent("MacCapture", isDirectory: true))
                }
                .frame(minWidth: 900, minHeight: 620)
                .onChange(of: settings.waitForSpeakerNames, initial: true) { _, wait in library.holdSummariesForSpeakerNames = wait }
        }
        .windowStyle(.automatic)
        .commands {
            AppCommands(navigation: navigation, client: pendantClient, sync: sync, library: library, settings: settings, updater: updater.updater)
        }
        Settings {
            SettingsView()
                .environmentObject(library)
                .environmentObject(settings)
                .frame(width: 580, height: 640)
        }
    }
}
