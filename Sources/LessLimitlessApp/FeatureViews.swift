import PendantKit
import Domain
import Foundation
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var settings: AppSettingsController
    @State private var query = ""
    @State private var sortOrder: LibrarySortOrder = .newest
    @State private var hideEmpty = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showingDeleteSelectionConfirmation = false

    private var recordings: [LibraryRecording] {
        let base = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? library.recordings
            : library.searchResults.map(\.recording)
        let filtered = hideEmpty ? base.filter { !$0.isEmptyTranscript } : base
        return sortOrder.sort(filtered)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Local recordings") {
                    ForEach(recordings) { recording in
                        if isSelecting {
                            SelectableRecordingRow(recording: recording, isSelected: selectedIDs.contains(recording.id))
                                .contentShape(Rectangle())
                                .onTapGesture { toggleSelection(recording.id) }
                        } else {
                            NavigationLink { LibraryDetailView(recording: recording) } label: {
                                LibraryRecordingRow(recording: recording)
                            }
                        }
                    }
                }
            }
            .overlay {
                if recordings.isEmpty {
                    ContentUnavailableView(
                        query.isEmpty ? "No local recordings" : "No matching recordings",
                        systemImage: query.isEmpty ? "waveform" : "magnifyingglass",
                        description: Text(library.errorMessage ?? (query.isEmpty ? "Sync your pendant to build your local library." : "Try other words."))
                    )
                }
            }
            .searchable(text: $query, prompt: "Search transcript, notes, tags, and summaries")
            .onChange(of: query) { _, value in
                selectedIDs.removeAll()
                Task { await library.search(value) }
            }
            .onChange(of: hideEmpty) { _, _ in selectedIDs.removeAll() }
            .task {
                await library.reload()
                await library.processPendingTranscriptions(job: settings.transcriptionJobTemplate, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil)
            }
            .onChange(of: settings.whisperModelPath) { _, _ in
                // A model just became available (first-run download): drain the queue.
                Task { await library.processPendingTranscriptions(job: settings.transcriptionJobTemplate, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil) }
            }
            .safeAreaInset(edge: .top) {
                if settings.needsModel || settings.downloadingModel != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Choose a transcription model").font(.headline)
                        Text("Recordings wait in the queue until a model is downloaded. You can change it later in Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                        WhisperModelPicker()
                    }
                    .padding()
                    .background(.bar)
                }
            }
            .navigationTitle("Library")
            .toolbar {
                if let total = library.transcriptionQueueTotal {
                    ToolbarItem {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Transcribing \(library.transcriptionQueueCompleted + 1) of \(total)")
                        }
                    }
                }
                ToolbarItem {
                    Menu {
                        Picker("Sort by", selection: $sortOrder) {
                            ForEach(LibrarySortOrder.allCases) { order in
                                Label(order.label, systemImage: order.symbol).tag(order)
                            }
                        }
                        Divider()
                        Toggle("Hide Recordings Without Speech", isOn: $hideEmpty)
                    } label: {
                        Label("View", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .help("Sort the list or hide recordings where no speech was found")
                }
                ToolbarItem {
                    Button(isSelecting ? "Done" : "Select") {
                        isSelecting.toggle()
                        selectedIDs.removeAll()
                    }
                }
                if isSelecting {
                    ToolbarItem {
                        Button("Select Empty") { selectedIDs = Set(recordings.filter(\.isEmptyTranscript).map(\.id)) }
                    }
                    if !selectedIDs.isEmpty {
                        ToolbarItem {
                            Button("Delete \(selectedIDs.count) Selected", systemImage: "trash") { showingDeleteSelectionConfirmation = true }
                        }
                    }
                }
            }
            .confirmationDialog(
                "Delete \(selectedIDs.count) selected recording(s)? Their audio, stored pendant pages, transcripts, summaries and tasks are removed permanently. This can't be undone.",
                isPresented: $showingDeleteSelectionConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete \(selectedIDs.count) Selected", role: .destructive) {
                    Task {
                        await library.deleteRecordings(ids: selectedIDs, encounterGapMilliseconds: settings.encounterGapMilliseconds)
                        selectedIDs.removeAll()
                        isSelecting = false
                    }
                }
            }
        }
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }
}

/// Row shown while `LibraryView` is in Select mode. Kept as its own view (not
/// inlined) so the checkbox's two ternaries don't blow up the enclosing
/// closure's type-checking time.
private struct SelectableRecordingRow: View {
    let recording: LibraryRecording
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            LibraryRecordingRow(recording: recording)
        }
    }
}

private struct LibraryRecordingRow: View {
    @EnvironmentObject private var library: LibraryController
    let recording: LibraryRecording

    private var isTranscribing: Bool { library.transcribingID == recording.id }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: sourceSymbol).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(recording.title).font(.headline)
                    if isTranscribing { ProgressView().controlSize(.small) }
                }
                if let preview = recording.semanticPreview {
                    Text(preview).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                } else {
                    Text(statusText)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(recording.source.displayName)
                    Text("·")
                    Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
                    if let duration = recording.duration {
                        Text("·")
                        Text(duration.formattedDuration)
                    }
                    ForEach(recording.tags, id: \.self) { Text($0).padding(.horizontal, 5).background(.quaternary, in: Capsule()) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(.vertical, 6)
    }

    /// `.ready` with no transcript segments means transcription ran and found no
    /// speech, not that it's still in progress — show that distinctly so it doesn't
    /// read as a stray processing-state word sitting where content would be.
    private var statusText: String {
        switch recording.processingState {
        case .ready: "No speech detected"
        default: recording.processingState.rawValue.capitalized
        }
    }

    private var sourceSymbol: String {
        switch recording.source {
        case .pendant: "wave.3.right"
        case .macApplication, .systemAudio: "macwindow"
        case .imported: "arrow.down.doc"
        }
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: sourceSymbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(recording.title).font(.headline)
                    StatusBadge(status: recording.status)
                }
                Text(recording.source.displayName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(recording.startedAt, style: .relative)
                    Text("·")
                    Text(recording.duration.formattedDuration)
                    ForEach(recording.tags, id: \.self) { tag in
                        Text(tag).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 7)
    }

    private var sourceSymbol: String {
        switch recording.source {
        case .pendant: "wave.3.right"
        case .macApplication, .systemAudio: "macwindow"
        case .imported: "arrow.down.doc"
        }
    }
}

private struct StatusBadge: View {
    let status: RecordingStatus

    var body: some View {
        if status != .ready {
            Text(status.rawValue.capitalized)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(status == .failed ? Color.red : Color.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }
    }
}

struct RecordView: View {
    @EnvironmentObject private var library: LibraryController
    @StateObject private var capture = MacAudioCaptureService()
    @State private var selectedApplication: MacAudioCaptureApplication?
    @State private var captureSystemAudio = true
    @State private var includeMicrophone = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                FeatureHeader(
                    symbol: capture.state == .recording ? "record.circle.fill" : "record.circle",
                    title: capture.state == .recording ? "Recording on this Mac" : "Record on this Mac",
                    subtitle: capture.errorMessage ?? statusText
                )
                GroupBox("Capture source") {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("Source", selection: $captureSystemAudio) {
                            Text("System audio").tag(true)
                            Text("One application").tag(false)
                        }.pickerStyle(.segmented)
                        if !captureSystemAudio {
                            Picker("Application", selection: $selectedApplication) {
                                Text("Choose an application…").tag(MacAudioCaptureApplication?.none)
                                ForEach(capture.eligibleApplications) { application in
                                    Text(application.name).tag(MacAudioCaptureApplication?.some(application))
                                }
                            }
                        }
                        Toggle("Include microphone", isOn: $includeMicrophone)
                        Divider()
                        LevelRow(label: "System audio", value: capture.systemAudioLevel)
                        if includeMicrophone { LevelRow(label: "Microphone", value: capture.microphoneLevel) }
                    }.padding(8)
                }
                HStack {
                    if capture.state == .recording {
                        Button("Stop Recording", systemImage: "stop.circle.fill") { Task { await capture.stop() } }
                            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    } else {
                        Button("Start Recording", systemImage: "record.circle.fill") { startCapture() }
                            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                            .disabled(!captureSystemAudio && selectedApplication == nil)
                        Button("Refresh Applications") { Task { await capture.refreshEligibleApplications() } }
                    }
                }
                Text("Audio stays on this Mac and is saved as you record, so a crash loses little. Recording needs Screen Recording permission; the microphone is only asked for when you turn it on.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 620)
            .padding(36)
        }
        .navigationTitle("Record")
        .task { await capture.refreshEligibleApplications() }
        .onAppear {
            capture.onRecordingFinished = { directory, request in
                Task { await library.registerCapture(directory: directory, request: request) }
            }
        }
    }

    private var statusText: String {
        switch capture.state {
        case .idle: "Preparing capture"
        case .requestingPermission: "Requesting permission"
        case .ready: "Ready to record locally"
        case .recording: "Recording locally"
        case .stopped: "Recording saved locally"
        case .failed: "Capture needs attention"
        }
    }

    private func startCapture() {
        let source: MacAudioCaptureSource = captureSystemAudio
            ? .systemAudio
            : .application(selectedApplication!)
        let request = MacAudioCaptureRequest(source: source, includeMicrophone: includeMicrophone)
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LessLimitless", isDirectory: true)
            .appendingPathComponent("MacCapture", isDirectory: true)
        Task { await capture.start(request: request, under: root) }
    }
}

private struct LevelRow: View {
    let label: String
    let value: Float
    var body: some View {
        HStack {
            Text(label).frame(width: 100, alignment: .leading)
            ProgressView(value: Double(value)).tint(.accentColor)
            Text("\(Int(value * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private enum SyncPhase { case reading, importing }

struct PendantView: View {
    @EnvironmentObject private var client: PendantClient
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var settings: AppSettingsController
    @State private var isSyncingToLibrary = false
    @State private var syncPhase: SyncPhase?
    @State private var syncStatusText: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                FeatureHeader(
                    symbol: "wave.3.right.circle",
                    title: client.connectedName ?? title,
                    subtitle: client.lastEvent
                )

                GroupBox {
                    VStack(spacing: 16) {
                        DetailLine(label: "Connection", value: stateLabel)
                        DetailLine(label: "Battery", value: client.batteryPercent.map { "\($0)%" } ?? "—")
                        DetailLine(label: "Pages saved on this Mac", value: "\(client.storedPageCount)")
                        if let status = client.deviceStatus {
                            if let used = status.usedPages, let total = status.totalPages {
                                DetailLine(label: "Pendant storage", value: "\(used) of \(total) pages used")
                            }
                            if let recording = status.recording {
                                DetailLine(label: "Pendant is", value: recording == .recording ? "Recording" : recording == .listening ? "Listening for speech" : "Not recording")
                            }
                        }
                        if let freed = client.lastFreed {
                            DetailLine(label: "Freed on pendant", value: "\(freed.count) page(s), \(freed.at.formatted(date: .omitted, time: .shortened))")
                        }
                        if client.state == .ready {
                            DetailLine(label: "Sync status", value: client.isSyncIdle ? "Looks complete (no new pages recently)" : "Receiving pages…")
                        }
                        Divider()
                        Label(
                            settings.freePendantStorageAfterSync
                                ? "After a sync, pages safely stored on this Mac are deleted from the pendant."
                                : "Sync only reads from the pendant. Nothing is deleted from it.",
                            systemImage: settings.freePendantStorageAfterSync ? "externaldrive.badge.minus" : "externaldrive.badge.checkmark"
                        )
                            .foregroundStyle(.secondary)
                    }.padding(8)
                } label: {
                    Label("Device", systemImage: "sensor")
                }

                if !client.candidates.isEmpty, client.state != .ready {
                    GroupBox("Nearby pendants") {
                        VStack(spacing: 8) {
                            ForEach(client.candidates) { candidate in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(candidate.name).fontWeight(.medium)
                                        Text(candidate.id.uuidString).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(candidate.rssi == 0 ? "Remembered" : "\(candidate.rssi) dBm")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Button("Connect") { client.connect(to: candidate.id) }
                                        .disabled(client.state == .connecting || client.state == .discoveringServices)
                                }
                                .padding(.vertical, 4)
                            }
                        }.padding(8)
                    }
                }

                HStack {
                    if client.state == .disabled {
                        Button("Enable Bluetooth") { client.enable() }.buttonStyle(.borderedProminent)
                    } else if client.state == .ready {
                        Button("Sync") {
                            Task {
                                isSyncingToLibrary = true
                                syncStatusText = nil
                                syncPhase = .reading
                                await client.readStoredPagesUntilIdle()
                                if settings.freePendantStorageAfterSync { client.freeSyncedPages() }
                                await importToLibrary(includePageCounts: true)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSyncingToLibrary)
                        Button("Disconnect") { client.disconnect() }
                        Menu("Advanced") {
                            Button("Read Stored Pages Only") { client.requestStoredPages() }
                            Button("Import to Library Only") { Task { isSyncingToLibrary = true; await importToLibrary() } }
                                .disabled(isSyncingToLibrary)
                            Button("Refresh Status") { client.requestDeviceStatus() }
                        }
                        .fixedSize()
                    } else {
                        Button("Scan Again") { client.scan() }.buttonStyle(.borderedProminent)
                            .disabled(client.state == .connecting || client.state == .discoveringServices)
                        Button("Stop Using Bluetooth") { client.disable() }
                    }
                }

                if let syncPhase {
                    VStack(spacing: 6) {
                        switch syncPhase {
                        case .reading:
                            // The pendant's used-page count is the best total available; it may
                            // not match pages received exactly, so the bar is capped at full.
                            if let used = client.deviceStatus?.usedPages, used > 0 {
                                ProgressView(value: Double(min(client.syncPagesReceived, used)), total: Double(used))
                                    .frame(maxWidth: 320)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            Text("Reading pages from the pendant… \(client.syncPagesReceived) received (\(client.syncPagesNew) new)")
                        case .importing:
                            ProgressView().controlSize(.small)
                            Text("Importing recordings…")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                } else if let syncStatusText {
                    Text(syncStatusText).font(.caption).foregroundStyle(.secondary)
                }

                PendantHelp()

                if let error = client.pageVaultError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 620)
            .padding(36)
        }
        .navigationTitle("Pendant")
    }

    private var title: String {
        switch client.state {
        case .ready: "Pendant connected"
        case .scanning: "Looking for your pendant"
        case .connecting, .discoveringServices: "Connecting"
        default: "No pendant connected"
        }
    }

    /// Decodes the vault's pages into Library recordings, then queues transcription.
    private func importToLibrary(includePageCounts: Bool = false) async {
        syncPhase = .importing
        let imported = await library.syncPendant(deviceName: client.connectedName ?? "Pendant", encounterGapMilliseconds: settings.encounterGapMilliseconds)
        if let error = library.errorMessage {
            syncStatusText = error
        } else {
            let result = imported > 0 ? "Synced \(imported) recording(s)." : "No new recordings to sync."
            let pages = includePageCounts && client.syncPagesReceived > 0 ? " Read \(client.syncPagesReceived) pages (\(client.syncPagesNew) new)." : ""
            syncStatusText = result + pages
        }
        syncPhase = nil
        isSyncingToLibrary = false
        await library.processPendingTranscriptions(job: settings.transcriptionJobTemplate, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil)
    }

    private var stateLabel: String {
        switch client.state {
        case .disabled: "Bluetooth not started"
        case .bluetoothUnavailable: "Bluetooth unavailable"
        case .unauthorized: "Bluetooth permission needed"
        case .disconnected: "Not connected"
        case .scanning: "Looking for your pendant"
        case .connecting, .discoveringServices: "Connecting…"
        case .ready: "Connected"
        }
    }
}

struct TasksView: View {
    @EnvironmentObject private var library: LibraryController
    @State private var showCompleted = false
    @State private var confirmingClear = false

    private var items: [ActionItem] {
        library.recordings
            .sorted { $0.startedAt > $1.startedAt }
            .flatMap(\.actionItems)
    }

    private func recording(for item: ActionItem) -> LibraryRecording? {
        library.recordings.first { $0.id == item.recordingID }
    }

    var body: some View {
        let open = items.filter { $0.state == .open }
        let completed = items.filter { $0.state == .completed }
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView("No action items yet", systemImage: "checklist", description: Text("Summarize a recording to extract action items."))
                } else {
                    List {
                        Section("Open") {
                            if open.isEmpty {
                                Text("Nothing left to do.").foregroundStyle(.secondary)
                            }
                            ForEach(open) { TaskRow(task: $0, recording: recording(for: $0)) }
                        }
                        if !completed.isEmpty {
                            Section {
                                DisclosureGroup("Completed (\(completed.count))", isExpanded: $showCompleted) {
                                    ForEach(completed) { TaskRow(task: $0, recording: recording(for: $0)) }
                                }
                            }
                        }
                    }
                    .animation(.default, value: items)
                }
            }
            .navigationTitle("Tasks")
            .navigationDestination(for: UUID.self) { id in
                if let recording = library.recordings.first(where: { $0.id == id }) {
                    LibraryDetailView(recording: recording)
                }
            }
            .toolbar {
                ToolbarItem {
                    Button("Clear Completed", systemImage: "trash") { confirmingClear = true }
                        .disabled(completed.isEmpty)
                }
            }
            .confirmationDialog(
                "Delete \(completed.count) completed task(s)? This can't be undone.",
                isPresented: $confirmingClear,
                titleVisibility: .visible
            ) {
                Button("Clear Completed", role: .destructive) { Task { await library.clearCompletedActionItems() } }
            }
        }
    }
}

/// One action item: tick it, double-click to edit, jump to its recording, or delete it.
private struct TaskRow: View {
    @EnvironmentObject private var library: LibraryController
    let task: ActionItem
    let recording: LibraryRecording?
    @State private var isEditing = false
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    private var isCompleted: Bool { task.state == .completed }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button {
                Task { await library.toggle(task) }
            } label: {
                Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isCompleted ? Color.green : Color.secondary)
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                if isEditing {
                    TextField("Task", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .focused($fieldFocused)
                        .onSubmit(commitEdit)
                        .onExitCommand { isEditing = false }
                } else {
                    Text(task.text)
                        .strikethrough(isCompleted)
                        .foregroundStyle(isCompleted ? .secondary : .primary)
                        .onTapGesture(count: 2, perform: beginEdit)
                }
                HStack(spacing: 6) {
                    if let owner = task.owner { Text(owner) }
                    if let recording {
                        NavigationLink(value: recording.id) {
                            Text("\(recording.title) · \(recording.startedAt.formatted(date: .abbreviated, time: .shortened))")
                        }.buttonStyle(.plain)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("Edit", action: beginEdit)
            Button("Delete", role: .destructive) { Task { await library.deleteActionItem(task) } }
        }
    }

    private func beginEdit() {
        text = task.text
        isEditing = true
        fieldFocused = true
    }

    private func commitEdit() {
        isEditing = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != task.text else { return }
        Task { await library.editActionItem(task, text: trimmed) }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsController
    @EnvironmentObject private var library: LibraryController
    @State private var confirmingRetranscribeAll = false

    var body: some View {
        Form {
            Section("Local transcription") {
                Picker("Spoken language", selection: $settings.transcriptionLanguage) {
                    ForEach(TranscriptionLanguage.allCases) { language in Text(language.label).tag(language) }
                }
                WhisperModelPicker()
                Button("Re-transcribe All Recordings…") { confirmingRetranscribeAll = true }
                    .disabled(settings.transcriptionJobTemplate == nil || library.transcribingID != nil)
                if let total = library.transcriptionQueueTotal {
                    ProgressView(value: Double(library.transcriptionQueueCompleted), total: Double(total)) {
                        Text("Transcribing \(min(library.transcriptionQueueCompleted + 1, total)) of \(total)")
                    }
                }
                Text("Use after changing the model or language. Replaces existing transcripts and summaries.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Advanced") {
                    TextField("whisper.cpp executable", text: $settings.whisperExecutablePath)
                    TextField("Model file", text: $settings.whisperModelPath)
                }
            }
            Section("Pendant") {
                Picker("Start a new recording after", selection: $settings.encounterGapMinutes) {
                    Text("30 seconds of silence").tag(0.5)
                    Text("1 minute").tag(1.0)
                    Text("2 minutes (default)").tag(2.0)
                    Text("5 minutes").tag(5.0)
                    Text("10 minutes").tag(10.0)
                }
                Toggle("Free pendant storage after syncing", isOn: $settings.freePendantStorageAfterSync)
                Text("Deletes pages from the pendant once they're safely stored here. Can't be undone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Summary provider") {
                Picker("Provider", selection: $settings.summaryProviderKind) {
                    ForEach(SummaryProviderKind.allCases) { kind in Text(kind.title).tag(kind) }
                }
                switch settings.summaryProviderKind {
                case .httpEndpoint:
                    TextField("OpenAI-compatible endpoint", text: $settings.llmEndpoint)
                    TextField("Model", text: $settings.llmModel)
                    SecureField("API key (Keychain)", text: $settings.providerKeyDraft)
                    Button("Save API Key in Keychain") { settings.saveProviderKey() }
                case .claudeCLI:
                    TextField("claude executable", text: $settings.claudeExecutablePath)
                    if settings.claudeExecutablePath.isEmpty {
                        Text("Not found. Install the claude CLI or set its path.").font(.caption).foregroundStyle(.secondary)
                    }
                case .codexCLI:
                    TextField("codex executable", text: $settings.codexExecutablePath)
                    if settings.codexExecutablePath.isEmpty {
                        Text("Not found. Install the codex CLI or set its path.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Auto-summarize after transcription", isOn: $settings.autoSummarize)
            }
            Section("Storage") {
                LabeledContent("Library", value: "Application Support/LessLimitless")
            }
            Section("Mac audio") {
                Toggle("Show Mac audio recording", isOn: $settings.showMacRecording)
            }
            Section("About") {
                let info = Bundle.main.infoDictionary
                LabeledContent("Version", value: "\(info?["CFBundleShortVersionString"] as? String ?? "dev") (\(info?["CFBundleVersion"] as? String ?? "0"))")
            }
            if let status = settings.statusMessage {
                Section { Text(status).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .confirmationDialog(
            "Re-transcribe all \(library.recordings.count(where: { $0.mediaRelativePath != nil })) recording(s) with the current model and language setting? This replaces existing transcripts and summaries.",
            isPresented: $confirmingRetranscribeAll,
            titleVisibility: .visible
        ) {
            Button("Re-transcribe All", role: .destructive) {
                Task {
                    await library.retranscribeAll(job: settings.transcriptionJobTemplate, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil)
                }
            }
        }
    }
}

private struct FeatureHeader: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 50)).foregroundStyle(Color.accentColor)
            Text(title).font(.title.bold())
            Text(subtitle).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
    }
}

private struct DetailLine: View {
    let label: String
    let value: String
    var body: some View {
        HStack { Text(label); Spacer(); Text(value).foregroundStyle(.secondary) }
    }
}

extension TimeInterval {
    var formattedDuration: String {
        let totalSeconds = max(0, Int(self))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
}

/// Lists the downloadable whisper models with their size/quality trade-off.
/// Shared by the first-run prompt and Settings.
struct WhisperModelPicker: View {
    @EnvironmentObject private var settings: AppSettingsController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(WhisperModel.allCases) { model in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(model.title) (\(model.sizeLabel))").fontWeight(.medium)
                        Text(model.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if settings.downloadingModel == model {
                        ProgressView(value: settings.downloadProgress).frame(width: 90)
                    } else if settings.isSelected(model) {
                        Label("In use", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Button(settings.isInstalled(model) ? "Use" : "Download") {
                            Task { await settings.useModel(model) }
                        }
                        .disabled(settings.downloadingModel != nil)
                    }
                }
            }
        }
    }
}

/// Pendant hardware tips. From Limitless's help pages (since offline) and community
/// guides, not tested on every firmware: the app is read-only and cannot control the pendant.
private struct PendantHelp: View {
    var body: some View {
        DisclosureGroup("Pendant help") {
            VStack(alignment: .leading, spacing: 14) {
                helpBlock("Pair with a different device", """
                    A pendant keeps one pairing. In the old Limitless app choose Forget This Device, then remove the pendant under System Settings > Bluetooth on this Mac and connect again. If the old device is gone, reset the pendant (below).
                    """)
                helpBlock("Reset the pendant", """
                    Press the button once and release, then press again and hold. Purple means it is resetting; blue means it is ready to pair. Reset it after syncing: a reset may erase recordings that have not been synced. A solid red light means the presses were too slow: hold the button until the red light goes out, then try again faster.
                    """)
                helpBlock("Light colors", """
                    Blue: ready to pair. Purple: resetting. Solid red: recovery mode (hold the button until it goes out). Blinking red is an error: 3 blinks recording is restarting, 4 temperature out of range, 10 out of memory; slow pulsing red means a microphone failed to start.
                    """)
                helpBlock("Start or stop listening", """
                    Long-press the pendant's button to turn listening off or on. The pendant's own light shows its state, and the Pendant page shows whether it is listening. This app cannot start or stop listening. It reads stored recordings and only deletes them from the pendant if you turn on \"Free pendant storage after syncing\" in Settings.
                    """)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func helpBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
