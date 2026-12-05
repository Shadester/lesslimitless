import Domain
import PendantKit
import SwiftUI

struct AppShellView: View {
    @EnvironmentObject private var settings: AppSettingsController
    @EnvironmentObject private var navigation: AppNavigation
    @EnvironmentObject private var client: PendantClient
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var sync: PendantSyncCoordinator

    private var visibleDestinations: [Destination] {
        Destination.allCases.filter { $0 != .record || settings.showMacRecording }
    }

    var body: some View {
        NavigationSplitView {
            List(visibleDestinations, selection: Binding(
                get: { Optional(navigation.destination) },
                set: { if let destination = $0 { navigation.destination = destination } }
            )) { destination in
                Label(destination.title, systemImage: destination.symbol)
                    .tag(destination)
            }
            .navigationTitle("Less Limitless")
            .safeAreaInset(edge: .bottom) {
                Label(settings.privacyStatus.text, systemImage: settings.privacyStatus.symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        } detail: {
            destinationView(navigation.destination)
                .id(navigation.destination)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: settings.showMacRecording) { _, shown in
            if !shown, navigation.destination == .record { navigation.destination = .library }
        }
        .task(id: client.state) { await autoSync() }
    }

    @ViewBuilder
    private func destinationView(_ destination: Destination) -> some View {
        switch destination {
        case .library: LibraryView()
        case .record: RecordView()
        case .pendant: PendantView()
        case .tasks: TasksView()
        }
    }

    /// While the pendant is connected: sync right away, then every ten minutes. Each pass
    /// is skipped if the setting is off; leaving the connected state cancels this task.
    private func autoSync() async {
        guard client.state == .ready else { return }
        try? await Task.sleep(for: .seconds(3))
        while !Task.isCancelled {
            if settings.autoSyncPendant {
                await sync.sync(client: client, library: library, settings: settings, automatic: true)
            }
            try? await Task.sleep(for: .seconds(600))
        }
    }
}

enum Destination: String, CaseIterable, Identifiable {
    case library
    case pendant
    case tasks
    case record

    var id: Self { self }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .library: "rectangle.stack"
        case .record: "record.circle"
        case .pendant: "wave.3.right.circle"
        case .tasks: "checklist"
        }
    }
}
