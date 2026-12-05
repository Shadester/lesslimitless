import SwiftUI

/// Which page is showing. Shared so menu commands (⌘1…⌘4) can switch pages.
@MainActor
final class AppNavigation: ObservableObject {
    @Published var destination: Destination = .library
}

/// What the recording detail page offers the menu bar. A nil action is greyed out.
struct RecordingActions {
    var transcribe: (() -> Void)?
    var summarize: (() -> Void)?
    var togglePlayback: (() -> Void)?
    var skipBack: (() -> Void)?
    var skipForward: (() -> Void)?
    var splitAtPlayhead: (() -> Void)?
    var mergeWithNext: (() -> Void)?
    var copyMarkdown: (() -> Void)?
    var showInFinder: (() -> Void)?
    var delete: (() -> Void)?
}

struct RecordingActionsKey: FocusedValueKey {
    typealias Value = RecordingActions
}

extension FocusedValues {
    var recordingActions: RecordingActions? {
        get { self[RecordingActionsKey.self] }
        set { self[RecordingActionsKey.self] = newValue }
    }
}
