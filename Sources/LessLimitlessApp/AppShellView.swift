import Domain
import SwiftUI

struct AppShellView: View {
    @EnvironmentObject private var settings: AppSettingsController
    @State private var selection: Destination? = .library

    private var visibleDestinations: [Destination] {
        Destination.allCases.filter { $0 != .record || settings.showMacRecording }
    }

    var body: some View {
        NavigationSplitView {
            List(visibleDestinations, selection: $selection) { destination in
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
            let current = selection ?? .library
            destinationView(current)
                .id(current)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func destinationView(_ destination: Destination) -> some View {
        switch destination {
        case .library: LibraryView()
        case .record: RecordView()
        case .pendant: PendantView()
        case .tasks: TasksView()
        case .settings: SettingsView()
        }
    }
}

enum Destination: String, CaseIterable, Identifiable {
    case library
    case record
    case pendant
    case tasks
    case settings

    var id: Self { self }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .library: "rectangle.stack"
        case .record: "record.circle"
        case .pendant: "wave.3.right.circle"
        case .tasks: "checklist"
        case .settings: "gearshape"
        }
    }
}
