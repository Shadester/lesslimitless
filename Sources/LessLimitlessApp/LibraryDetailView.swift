import Domain
import SwiftUI

struct LibraryDetailView: View {
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var settings: AppSettingsController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LibraryRecording
    /// The title, tags and notes as last stored; tells the user's edits apart from library updates.
    @State private var baseline: RecordingEdits
    @State private var detailsExpanded = false
    @State private var confirmingDeleteAudio = false
    @State private var confirmingDelete = false
    @StateObject private var playback = LibraryPlaybackController()

    private var isWorking: Bool { library.transcribingID == draft.id }

    init(recording: LibraryRecording) {
        _draft = State(initialValue: recording)
        _baseline = State(initialValue: RecordingEdits(recording))
    }

    private var editable: RecordingEdits { RecordingEdits(draft) }

    private var needsTranscript: Bool { draft.mediaRelativePath != nil && draft.transcriptSegments.isEmpty }
    private var needsSummary: Bool { !draft.transcriptSegments.isEmpty && latestSummary == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                DisclosureGroup("Details", isExpanded: $detailsExpanded) { detailsBody }
                if let summary = latestSummary { summaryCard(summary) }
                if !draft.actionItems.isEmpty { actionItemsCard }
                transcriptBody
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) { if draft.mediaRelativePath != nil { playerBar } }
        .navigationTitle(draft.title)
        .toolbar {
            ToolbarItemGroup {
                if isWorking { ProgressView().controlSize(.small) }
                // Transcription and summaries run by themselves after a sync; these only
                // appear when one is missing (it failed, or there was no model or provider yet).
                if needsTranscript {
                    Button("Transcribe") { transcribe() }
                        .disabled(settings.transcriptionJobTemplate == nil || isWorking)
                }
                if needsSummary {
                    Button("Summarize") { summarize() }
                        .disabled(settings.summaryBackend == nil || isWorking)
                }
                Menu {
                    Section("Redo") {
                        Button("Transcribe Again") { transcribe() }
                            .disabled(settings.transcriptionJobTemplate == nil || draft.mediaRelativePath == nil || isWorking)
                        Button("Summarize Again") { summarize() }
                            .disabled(settings.summaryBackend == nil || draft.transcriptSegments.isEmpty || isWorking)
                    }
                    Section("Delete") {
                        Button("Delete Audio Only…") { confirmingDeleteAudio = true }
                            .disabled(draft.mediaRelativePath == nil || isWorking)
                        Button("Delete Audio and Text…", role: .destructive) { confirmingDelete = true }
                    }
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                        .labelStyle(.titleAndIcon)
                }
                .help("Transcribe or summarize again, or delete this recording")
            }
        }
        .confirmationDialog(
            "Delete the audio only? The audio is removed permanently. The transcript, summary, tasks and notes stay. This can't be undone.",
            isPresented: $confirmingDeleteAudio,
            titleVisibility: .visible
        ) {
            Button("Delete Audio Only", role: .destructive) {
                playback.stop()
                Task { await library.deleteAudio(draft, encounterGapMilliseconds: settings.encounterGapMilliseconds) }
            }
        }
        .confirmationDialog(
            "Delete the audio and the text? The audio, transcript, summary and tasks are removed permanently. This can't be undone.",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Audio and Text", role: .destructive) {
                playback.stop()
                Task {
                    await library.delete(draft, encounterGapMilliseconds: settings.encounterGapMilliseconds)
                    dismiss()
                }
            }
        }
        .task {
            if let url = await library.mediaURL(for: draft) { playback.load(url) }
        }
        .task(id: editable) {
            // Debounced autosave: restarts on every keystroke, saves after a quiet second.
            guard editable != baseline else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await library.saveEdits(of: draft.id, title: draft.title, tags: draft.tags, notes: draft.notes)
        }
        .onDisappear {
            playback.stop()
            // The debounce is cancelled with the view, so flush any edit it had not saved yet.
            let id = draft.id, edits = editable, library = library
            if edits != baseline { Task { await library.saveEdits(of: id, title: edits.title, tags: edits.tags, notes: edits.notes) } }
        }
        .onReceive(library.$recordings) { recordings in
            guard let updated = recordings.first(where: { $0.id == draft.id }) else { return }
            let stored = RecordingEdits(updated)
            if editable == baseline || editable == stored {
                // Nothing of yours is pending (or it just landed): follow the library, which
                // also picks up a title the summary generated.
                draft = updated
            } else {
                // You are mid-edit: take everything new except the fields you changed, so a
                // title generated meanwhile survives an edit to the notes.
                draft = editable.applied(to: updated, since: baseline)
            }
            baseline = stored
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(draft.title).font(.largeTitle).bold()
            Text(metaLine).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var metaLine: String {
        var parts = [draft.source.displayName]
        if let duration = draft.duration { parts.append(duration.formattedDuration) }
        parts.append(draft.startedAt.formatted(date: .abbreviated, time: .shortened))
        if draft.mediaRelativePath == nil { parts.append("Audio deleted") }
        return parts.joined(separator: " · ")
    }

    private var detailsBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Title", text: $draft.title)
            TextField("Tags (comma-separated)", text: Binding(
                get: { draft.tags.joined(separator: ", ") },
                set: { draft.tags = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            ))
            LabeledContent("State", value: draft.processingState.rawValue.capitalized)
            TextEditor(text: $draft.notes).frame(minHeight: 100)
        }
        .padding(.top, 8)
        .textFieldStyle(.roundedBorder)
    }

    private var latestSummary: LibraryGeneratedArtifact? {
        draft.generatedArtifacts.last(where: { $0.kind.hasPrefix("summary") })
    }

    private func summaryCard(_ summary: LibraryGeneratedArtifact) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Summary").font(.headline)
            Text(summary.text).textSelection(.enabled)
            Text("Generated \(summary.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private var actionItemsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Action items").font(.headline)
            ForEach(draft.actionItems) { item in
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        Task { await library.toggle(item) }
                    } label: {
                        Image(systemName: item.state == .completed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.state == .completed ? Color.green : Color.secondary)
                    }.buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text).strikethrough(item.state == .completed)
                        if let owner = item.owner {
                            Text(owner).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var transcriptBody: some View {
        Text("Transcript").font(.headline)
        if draft.transcriptSegments.isEmpty {
            Text(transcriptEmptyState).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(draft.transcriptSegments) { segment in
                    segmentRow(segment)
                }
            }
        }
    }

    private var transcriptEmptyState: String {
        switch draft.processingState {
        case .captured: "Not transcribed yet."
        case .queued: "Queued for transcription."
        case .processing: "Transcribing…"
        case .ready: "No transcript."
        case .failed: "Transcription failed."
        }
    }

    private func segmentRow(_ segment: TranscriptSegment) -> some View {
        let isActive = playback.currentTime >= segment.startTime && playback.currentTime < segment.endTime
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(segment.startTime.formattedDuration)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
            Text(segment.text).textSelection(.enabled)
        }
        .padding(6)
        .background(isActive ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { playback.seek(to: segment.startTime) }
    }

    private var playerBar: some View {
        HStack(spacing: 12) {
            Button(action: { playback.toggle() }) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .disabled(!playback.isReady)
            if let duration = playback.duration, duration > 0 {
                Slider(
                    value: Binding(
                        get: { playback.currentTime },
                        set: { playback.seek(to: $0) }
                    ),
                    in: 0...duration
                )
                .disabled(!playback.isReady)
                Text("\(playback.currentTime.formattedDuration) / \(duration.formattedDuration)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let error = playback.errorMessage {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(.bar)
    }

    private func transcribe() {
        guard let template = settings.transcriptionJobTemplate else { return }
        Task { await library.transcribe(draft, job: template) }
    }

    private func summarize() {
        guard let backend = settings.summaryBackend else { return }
        Task { await library.generateSummary(draft, backend: backend) }
    }
}
