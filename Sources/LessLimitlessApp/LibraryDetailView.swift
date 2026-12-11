import AppKit
import Domain
import SwiftUI

struct LibraryDetailView: View {
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var settings: AppSettingsController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LibraryRecording
    /// The title, tags and notes as last stored; tells the user's edits apart from library updates.
    @State private var baseline: RecordingEdits
    @State private var confirmingDeleteAudio = false
    @State private var confirmingDelete = false
    @State private var showingSuggestions = false
    @State private var showEnglish = false
    @State private var showHidden = false
    /// The selected transcript lines, the one clicked last (where a Shift-click range starts), and lines waiting for the user to confirm deleting them.
    @State private var selectedLines: Set<UUID> = []
    @State private var anchorLine: UUID?
    /// A transcript line to select, scroll to and cue, from a task's "where was this said".
    @State private var jumpTarget: UUID?
    @State private var pendingDelete: Set<UUID> = []
    @State private var editingSummary = false
    @State private var summaryDraft = ""
    @State private var confirmingResummarize = false
    @State private var confirmingTranslate = false
    @FocusState private var titleFocused: Bool
    @State private var tab: DetailTab
    @State private var confirmingClean = false
    @State private var editingCleanText = false
    @State private var cleanTextDraft = ""
    @State private var cutNotice: String?
    @StateObject private var playback = LibraryPlaybackController()

    private var activity: Activity? { library.activity(for: draft.id) }
    private var isWorking: Bool { activity != nil || library.isCuttingConversations }
    /// Why this recording can't be cut or merged, or nil if it can.
    private var cutBlocker: String? { library.conversationEditBlocker(for: draft) }

    /// The pendant recordings just before and after this one in time.
    private var neighbors: (previous: LibraryRecording?, next: LibraryRecording?) {
        let pendant = library.recordings
            .filter { if case .pendant = $0.source { return true } else { return false } }
            .sorted { $0.startedAt < $1.startedAt }
        guard let index = pendant.firstIndex(where: { $0.id == draft.id }) else { return (nil, nil) }
        return (index > 0 ? pendant[index - 1] : nil, index + 1 < pendant.count ? pendant[index + 1] : nil)
    }

    init(recording: LibraryRecording, jumpTo: UUID? = nil) {
        _draft = State(initialValue: recording)
        _jumpTarget = State(initialValue: jumpTo)
        _tab = State(initialValue: jumpTo != nil || recording.latestSummary == nil ? .transcript : .overview)
        _baseline = State(initialValue: RecordingEdits(recording))
    }

    private enum DetailTab: String, CaseIterable, Identifiable {
        case overview, transcript, cleanText, notes
        var id: Self { self }
        var label: String {
            switch self {
            case .overview: "Overview"
            case .transcript: "Transcript"
            case .cleanText: "Clean text"
            case .notes: "Notes"
            }
        }
    }

    /// The summary and what came out of it: decisions, action items, open questions.
    @ViewBuilder
    private var overviewTab: some View {
        if let summary = draft.latestSummary { summaryCard(summary) }
        if !draft.decisions.isEmpty { listCard(.decisions, draft.decisions) }
        if !draft.actionItems.isEmpty { actionItemsCard }
        if !draft.openQuestions.isEmpty { listCard(.openQuestions, draft.openQuestions) }
        if draft.latestSummary == nil {
            Text(draft.transcriptSegments.isEmpty
                 ? "Nothing to summarize until the recording is transcribed."
                 : settings.autoSummarize && settings.waitForSpeakerNames && draft.hasUnnamedSpeakers
                 ? "Waiting for speaker names. Name them in the Transcript tab, then use Summarize in the toolbar."
                 : "No summary yet. Use Summarize in the toolbar.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cleanTextTab: some View {
        if let clean = draft.latestCleanText {
            cleanTextCard(clean)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("The transcript written out as clean, readable text. It is sent to your summary provider, and the original stays as it is.")
                    .foregroundStyle(.secondary)
                Button("Write Cleanly…") { confirmingClean = true }
                    .disabled(draft.visibleSegments.isEmpty || settings.summaryBackend == nil || isWorking)
            }
        }
    }

    private var editable: RecordingEdits { RecordingEdits(draft) }

    private var needsTranscript: Bool { draft.mediaRelativePath != nil && draft.transcriptSegments.isEmpty }
    private var needsSummary: Bool { !draft.transcriptSegments.isEmpty && draft.latestSummary == nil }

    var body: some View {
        withLifecycle(withSheetAndDeletes(withConfirmations(page)))
            // Once the clean text arrives, show it.
            .onChange(of: draft.latestCleanText?.id) { old, new in if old == nil, new != nil { tab = .cleanText } }
    }

    private var tabPicker: some View {
        Picker("Section", selection: $tab) {
            ForEach(DetailTab.allCases) { (item: DetailTab) in
                Text(item.label).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .overview:
            overviewTab
        case .transcript:
            if !speakerLabels.isEmpty { speakersCard }
            transcriptBody
        case .cleanText:
            cleanTextTab
        case .notes:
            notesCard
        }
    }

    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if let activity { activityBanner(activity) }
                    tabPicker
                    tabContent
                }
                .padding()
            }
            .task(id: jumpTarget) { await jump(with: proxy) }
        }
        .onDeleteCommand { if !selectedLines.isEmpty { pendingDelete = selectedLines } }
        .onExitCommand { selectedLines = [] }
        .safeAreaInset(edge: .bottom) { if draft.mediaRelativePath != nil { playerBar } }
        .navigationTitle(draft.title)
        .toolbar {
            // Its own item with a button-sized frame, so the spinner sits centred in its capsule instead of
            // being squeezed in beside the Share button.
            ToolbarItem {
                if isWorking { ProgressView().controlSize(.small).frame(width: 28, height: 28) }
            }
            ToolbarItemGroup {
                // Transcription and summaries run by themselves after a sync; these only
                // appear when one is missing (it failed, or there was no model or provider yet).
                if needsTranscript {
                    Button("Transcribe") { transcribe() }
                        .disabled(settings.transcriptionChoice == nil || isWorking)
                }
                if needsSummary {
                    Button("Summarize") { summarize() }
                        .disabled(settings.summaryBackend == nil || isWorking)
                }
                ShareLink(item: draft.markdown(), subject: Text(draft.title)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .help("Share this recording as text")
                Menu {
                    Menu("Copy") {
                        Button("Everything (Markdown)") { copyMarkdown() }
                        Divider()
                        ForEach(LibraryExportPart.allCases.filter(draft.has)) { part in
                            Button(part.title) { copy(part) }
                        }
                    }
                    Menu("Save to File") {
                        Button("Everything…") { save(nil) }
                        Divider()
                        ForEach(LibraryExportPart.allCases.filter(draft.has)) { part in
                            Button("\(part.title)…") { save(part) }
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .help("Copy or save the whole recording, or one part of it")
                Menu {
                    Section {
                        Button("Show Audio in Finder") { showInFinder() }
                            .disabled(draft.mediaRelativePath == nil)
                    }
                    Section("Conversations") {
                        Button("Split Recording at Current Position") { splitAtPlayhead() }
                            .disabled(cutBlocker != nil || !playback.isReady || isWorking)
                            .help("Cuts this recording in two where the audio player is now. Play to the spot first.")
                        Button("Find Conversations…") { showingSuggestions = true }
                            .disabled(cutBlocker != nil || draft.transcriptSegments.isEmpty || settings.summaryBackend == nil || isWorking)
                        Button("Merge with Previous Conversation") { merge(with: neighbors.previous, isNext: false) }
                            .disabled(cutBlocker != nil || neighbors.previous == nil || isWorking)
                        Button("Merge with Next Conversation") { merge(with: neighbors.next, isNext: true) }
                            .disabled(cutBlocker != nil || neighbors.next == nil || isWorking)
                    }
                    Section("Language") {
                        Button("Write Cleanly…") { confirmingClean = true }
                            .disabled(draft.visibleSegments.isEmpty || settings.summaryBackend == nil || isWorking)
                        Button("Translate to English…") { confirmingTranslate = true }
                            .disabled(draft.transcriptSegments.isEmpty || !draft.englishSegments.isEmpty || draft.language == "en"
                                      || settings.summaryBackend == nil || isWorking)
                    }
                    Section("Redo") {
                        Button("Transcribe Again") { transcribe() }
                            .disabled(settings.transcriptionChoice == nil || draft.mediaRelativePath == nil || isWorking)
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
                .help("Copy, transcribe or summarize again, or delete this recording")
            }
        }
        .focusedSceneValue(\.recordingActions, menuActions)
    }

    // The modifiers are applied in separate groups: one long chain takes the compiler too long to type-check on a slow machine.
    private func withConfirmations<V: View>(_ view: V) -> some View {
        view
        .confirmationDialog(
            "Replace your edited summary with a new one? Your wording is lost. Put corrections in Notes first and they are used.",
            isPresented: $confirmingResummarize,
            titleVisibility: .visible
        ) {
            Button("Summarize Again", role: .destructive) { runSummary() }
        }
        .confirmationDialog(
            "Write the transcript out as clean, readable text? It is added as its own card; the transcript stays as it is. \(settings.summaryPrivacyStatus.text == "Local only" ? "The text stays on this Mac." : "The transcript text is sent to your summary provider (\(settings.summaryPrivacyStatus.text)).")",
            isPresented: $confirmingClean,
            titleVisibility: .visible
        ) {
            Button("Write Cleanly") {
                guard let backend = settings.summaryBackend else { return }
                Task { await library.writeCleanly(draft, backend: backend) }
            }
        }
        .confirmationDialog(
            "Translate the transcript to English? It is added next to the original, which stays as it is. \(settings.summaryPrivacyStatus.text == "Local only" ? "The text stays on this Mac." : "The transcript text is sent to your summary provider (\(settings.summaryPrivacyStatus.text)).")",
            isPresented: $confirmingTranslate,
            titleVisibility: .visible
        ) {
            Button("Translate to English") {
                guard let backend = settings.summaryBackend else { return }
                Task {
                    await library.translateToEnglish(draft, backend: backend)
                    showEnglish = true
                }
            }
        }
    }

    private func withSheetAndDeletes<V: View>(_ view: V) -> some View {
        view
        .sheet(isPresented: $showingSuggestions) {
            if let backend = settings.summaryBackend {
                ConversationSuggestionsSheet(recording: draft, backend: backend) { runCuts($0) }
            }
        }
        .confirmationDialog(
            "Delete \(pendingDelete.count) line(s) from the transcript? The audio stays as it is. This can't be undone.",
            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }),
            titleVisibility: .visible
        ) {
            Button("Delete \(pendingDelete.count) Line(s)", role: .destructive) {
                let ids = pendingDelete
                pendingDelete = []
                selectedLines.subtract(ids)
                Task { await library.deleteSegments(ids, in: draft.id) }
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
    }

    private func withLifecycle<V: View>(_ view: V) -> some View {
        view
        .task(id: draft.mediaRelativePath) {
            // Also runs again when a cut or merge gives this recording new audio.
            playback.stop()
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
            TextField("Title", text: $draft.title)
                .font(.largeTitle.bold())
                .textFieldStyle(.plain)
                .focused($titleFocused)
                // The window gives its first text field focus when it opens, which selects the whole title. Give it
                // up on the next turn of the run loop, so the title is only edited when it is clicked.
                .onAppear { DispatchQueue.main.async { titleFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) } }
            Text(metaLine).font(.subheadline).foregroundStyle(.secondary)
            if let cutNotice { Text(cutNotice).font(.caption).foregroundStyle(.secondary) }
            if let blocker = cutBlocker, case .pendant = draft.source {
                Text(blocker).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var metaLine: String {
        var parts = [draft.source.displayName]
        if let duration = draft.duration { parts.append(duration.formattedDuration) }
        parts.append(draft.startedAt.formatted(date: .abbreviated, time: .shortened))
        if let language = draft.language, let name = Locale(identifier: "en").localizedString(forLanguageCode: language) { parts.append(name) }
        if draft.mediaRelativePath == nil { parts.append("Audio deleted") }
        // No page times (the pendant's clock was never set, or its pages are gone): times of day count from the sync.
        if case .pendant = draft.source, draft.mediaRelativePath != nil, draft.clockAnchors.isEmpty { parts.append("Time of day approximate") }
        return parts.joined(separator: " · ")
    }

    private func activityBanner(_ activity: Activity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ActivityLine(activity: activity).font(.callout)
            if activity.kind == .transcribing, !draft.transcriptSegments.isEmpty {
                Text("The current transcript stays until the new one is ready.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Notes").font(.headline)
                Spacer()
                if draft.has(.notes) { copyButton(.notes) }
            }
            Text("Also given to the summary, so write who is speaking or how names are spelled.").font(.caption).foregroundStyle(.secondary)
            TextField("Tags (comma-separated)", text: Binding(
                get: { draft.tags.joined(separator: ", ") },
                set: { draft.tags = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            ))
            .textFieldStyle(.roundedBorder)
            TextEditor(text: $draft.notes)
                .font(.body)
                .frame(minHeight: 70)
                .scrollContentBackground(.hidden)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func summaryCard(_ summary: LibraryGeneratedArtifact) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Summary").font(.headline)
                Spacer()
                if !editingSummary {
                    copyButton(.summary)
                    Button("Edit", systemImage: "pencil") {
                        summaryDraft = summary.text
                        editingSummary = true
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.titleAndIcon)
                    .help("Correct the summary yourself")
                }
            }
            if editingSummary {
                TextEditor(text: $summaryDraft)
                    .font(.body)
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                HStack {
                    Button("Save") {
                        editingSummary = false
                        Task { await library.editSummary(of: draft.id, text: summaryDraft) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(summaryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel", role: .cancel) { editingSummary = false }
                    Spacer()
                    Text("Summarize Again uses your Notes below, so add corrections there too.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(summary.text).textSelection(.enabled)
                Text(summary.isEditedByUser
                     ? "Edited by you"
                     : "Generated \(summary.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    /// The diarized labels in the transcript, in order of first appearance.
    private var speakerLabels: [String] {
        var seen = Set<String>()
        return draft.transcriptSegments.compactMap(\.speaker).filter { seen.insert($0).inserted }
    }

    /// For a voice the detector split in two: move this speaker's lines to another one.
    private func mergeMenu(for label: String) -> some View {
        Menu("Merge into…", systemImage: "arrow.triangle.merge") {
            ForEach(speakerLabels.filter { $0 != label }, id: \.self) { other in
                Button(draft.speakerName(other)) { Task { await library.mergeSpeakers(of: draft.id, from: label, into: other) } }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Count this speaker's lines as another speaker's")
    }

    private var speakersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Speakers").font(.headline)
            ForEach(speakerLabels, id: \.self) { label in
                let lines = draft.transcriptSegments.filter { $0.speaker == label }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(label).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                    SpeakerNameField(name: draft.speakerNames[label] ?? "") { name in
                        Task { await library.renameSpeaker(of: draft.id, label: label, to: name) }
                    }
                    .frame(width: 180)
                    if draft.guessedSpeakerLabels.contains(label) {
                        Button("Confirm", systemImage: "checkmark.circle") {
                            Task { await library.confirmSpeaker(of: draft.id, label: label) }
                        }
                        .buttonStyle(.borderless)
                        .help("Guessed from the voice. Confirm the name, or type another.")
                    }
                    let allHidden = lines.allSatisfy { draft.hiddenSegmentIDs.contains($0.id) }
                    Button(allHidden ? "Show lines" : "Hide lines", systemImage: allHidden ? "eye" : "eye.slash") {
                        Task { await library.setHidden(Set(lines.map(\.id)), !allHidden, in: draft.id) }
                    }
                    .buttonStyle(.borderless)
                    .help(allHidden ? "Show this speaker's lines again" : "Hide this speaker's lines, for example background music")
                    if speakerLabels.count > 1 { mergeMenu(for: label) }
                    Text("\(lines.count) lines · “\(lines.first?.text.trimmingCharacters(in: .whitespaces) ?? "")”")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Text("Names show on every line from that speaker, and Summarize Again uses them. A name marked “Confirm” was guessed from the voice. If one person was split into two speakers, use Merge into… on one of them. Hidden lines stay in the transcript but are left out of summaries and exports.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func cleanTextCard(_ clean: LibraryGeneratedArtifact) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Clean text").font(.headline)
                Spacer()
                if !editingCleanText {
                    Button("Copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(clean.text, forType: .string)
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.titleAndIcon)
                    Button("Edit", systemImage: "pencil") {
                        cleanTextDraft = clean.text
                        editingCleanText = true
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.titleAndIcon)
                    .help("Edit the text, for example to delete the notes once you have read them")
                }
            }
            if editingCleanText {
                TextEditor(text: $cleanTextDraft)
                    .font(.body)
                    .frame(minHeight: 240)
                    .scrollContentBackground(.hidden)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                HStack {
                    Button("Save") {
                        editingCleanText = false
                        Task { await library.editCleanText(of: draft.id, text: cleanTextDraft) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel", role: .cancel) { editingCleanText = false }
                }
            } else {
                Text(clean.text).textSelection(.enabled)
            }
            Text("Written \(clean.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(clean.kind.replacingOccurrences(of: "clean text · ", with: ""))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func listCard(_ part: LibraryExportPart, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(part.title).font(.headline)
                Spacer()
                copyButton(part)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Label { Text(item).textSelection(.enabled) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private var actionItemsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Action items").font(.headline)
                Spacer()
                copyButton(.actionItems)
            }
            ForEach(draft.actionItems) { item in
                let line = draft.visibleSegments.first { $0.id == item.sourceSegmentID }?.id
                TaskRow(task: item, recording: nil, showSource: line.map { id in { tab = .transcript; jumpTarget = id } })
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var transcriptBody: some View {
        HStack {
            Text("Transcript").font(.headline)
            if !draft.englishSegments.isEmpty {
                Picker("Language", selection: $showEnglish) {
                    Text(originalLanguageName).tag(false)
                    Text("English").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if !draft.hiddenSegmentIDs.isEmpty {
                Toggle("Show \(draft.hiddenSegmentIDs.count) hidden", isOn: $showHidden).toggleStyle(.button).controlSize(.small)
            }
            Spacer()
            if !draft.transcriptSegments.isEmpty { copyButton(.transcript) }
        }
        if cutBlocker == nil, !draft.transcriptSegments.isEmpty {
            Text("Right-click a line to start a new conversation there.").font(.caption).foregroundStyle(.secondary)
        }
        if draft.transcriptSegments.isEmpty {
            Text(transcriptEmptyState).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(displayedSegments) { segment in
                    segmentRow(segment)
                }
            }
        }
    }

    /// The lines on screen: the original or English text, without hidden lines unless they are being shown.
    private var displayedSegments: [TranscriptSegment] {
        (showEnglish && !draft.englishSegments.isEmpty ? draft.englishSegments : draft.transcriptSegments)
            .filter { showHidden || !draft.hiddenSegmentIDs.contains($0.id) }
    }

    private func jump(with proxy: ScrollViewProxy) async {
        guard let id = jumpTarget, let line = draft.transcriptSegments.first(where: { $0.id == id }) else { return }
        selectedLines = [id]
        anchorLine = id
        // The transcript rows and the audio both appear shortly after the page does.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            if playback.isReady || draft.mediaRelativePath == nil { break }
        }
        playback.seek(to: line.startTime)
        withAnimation { proxy.scrollTo(id, anchor: .center) }
        jumpTarget = nil
    }

    /// A click selects the line (and plays from it). Shift-click selects everything from the last clicked line; Cmd-click adds or removes one.
    private func click(_ segment: TranscriptSegment) {
        let shown = displayedSegments.map(\.id)
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = anchorLine, let a = shown.firstIndex(of: anchor), let b = shown.firstIndex(of: segment.id) {
            selectedLines = Set(shown[min(a, b)...max(a, b)])
            return
        }
        if flags.contains(.command) {
            if selectedLines.contains(segment.id) { selectedLines.remove(segment.id) } else { selectedLines.insert(segment.id) }
        } else {
            selectedLines = [segment.id]
            playback.seek(to: segment.startTime)
        }
        anchorLine = segment.id
    }

    /// Every line (shown or hidden) before or after `segment` in the transcript.
    private func lines(_ side: LineSide, _ segment: TranscriptSegment) -> Set<UUID> {
        let all = draft.transcriptSegments
        guard let index = all.firstIndex(where: { $0.id == segment.id }) else { return [] }
        return Set((side == .before ? all[..<index] : all[(index + 1)...]).map(\.id))
    }

    private enum LineSide { case before, after }

    /// "Swedish" for the original-language side of the transcript switch.
    private var originalLanguageName: String {
        draft.language.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) } ?? "Original"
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
        let hidden = draft.hiddenSegmentIDs.contains(segment.id)
        let selected = selectedLines.contains(segment.id)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(draft.clockText(atOffset: segment.startTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
                .help("\(segment.startTime.formattedDuration) into the audio")
            Text("\(Text(segment.speaker.map { draft.speakerName($0) + ": " } ?? "").bold())\(segment.text)")
            Spacer(minLength: 0)
            Menu {
                Button(hidden ? "Show Line" : "Hide Line", systemImage: hidden ? "eye" : "eye.slash") {
                    Task { await library.setHidden([segment.id], !hidden, in: draft.id) }
                }
                Divider()
                Button("Delete Line…", systemImage: "trash") { pendingDelete = [segment.id] }
                Button("Delete All Lines Above…", systemImage: "arrow.up.to.line") { pendingDelete = lines(.before, segment) }
                    .disabled(lines(.before, segment).isEmpty)
                Button("Delete All Lines Below…", systemImage: "arrow.down.to.line") { pendingDelete = lines(.after, segment) }
                    .disabled(lines(.after, segment).isEmpty)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Hide or delete this line, or everything above or below it")
        }
        .opacity(hidden ? 0.45 : 1)
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.3) : (isActive ? Color.accentColor.opacity(0.15) : .clear), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { click(segment) }
        .contextMenu {
            // On a selected line the menu acts on the whole selection, otherwise on this line.
            let target = selected ? selectedLines : [segment.id]
            let count = target.count == 1 ? "Line" : "\(target.count) Lines"
            Button("Hide \(count)") { hideLines(target) }
            Button("Copy \(count)") { copyLines(target) }
            Button("Delete \(count)…", role: .destructive) { pendingDelete = target }
            Divider()
            if cutBlocker == nil {
                Button("Start a New Conversation Here") { runCuts([ConversationCutRequest(time: segment.startTime, title: nil)]) }
                    .disabled(isWorking)
            }
        }
    }

    private func hideLines(_ ids: Set<UUID>) {
        selectedLines = []
        Task { await library.setHidden(ids, true, in: draft.id) }
    }

    private func copyLines(_ ids: Set<UUID>) {
        let text = displayedSegments.filter { ids.contains($0.id) }.map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var playerBar: some View {
        HStack(spacing: 12) {
            Button(action: { playback.toggle() }) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .disabled(!playback.isReady)
            Button { playback.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                .disabled(!playback.isReady)
                .help("Back 15 seconds")
            Button { playback.skip(by: 15) } label: { Image(systemName: "goforward.15") }
                .disabled(!playback.isReady)
                .help("Forward 15 seconds")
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
            Menu("\(playback.rate.formatted())×") {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { speed in
                    Button { playback.setRate(speed) } label: {
                        if playback.rate == speed { Label("\(speed.formatted())×", systemImage: "checkmark") } else { Text("\(speed.formatted())×") }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Playback speed")
            Spacer()
        }
        .padding()
        .background(.bar)
    }

    private var menuActions: RecordingActions {
        let canTranscribe = settings.transcriptionChoice != nil && draft.mediaRelativePath != nil && !isWorking
        let canSummarize = settings.summaryBackend != nil && !draft.transcriptSegments.isEmpty && !isWorking
        return RecordingActions(
            transcribe: canTranscribe ? { transcribe() } : nil,
            summarize: canSummarize ? { summarize() } : nil,
            togglePlayback: playback.isReady ? { playback.toggle() } : nil,
            skipBack: playback.isReady ? { playback.skip(by: -15) } : nil,
            skipForward: playback.isReady ? { playback.skip(by: 15) } : nil,
            splitAtPlayhead: cutBlocker == nil && playback.isReady && !isWorking ? { splitAtPlayhead() } : nil,
            mergeWithNext: cutBlocker == nil && neighbors.next != nil && !isWorking ? { merge(with: neighbors.next, isNext: true) } : nil,
            copyMarkdown: { copyMarkdown() },
            showInFinder: draft.mediaRelativePath != nil ? { showInFinder() } : nil,
            delete: { confirmingDelete = true }
        )
    }

    private func splitAtPlayhead() {
        runCuts([ConversationCutRequest(time: playback.currentTime, title: nil)])
    }

    private func runCuts(_ requests: [ConversationCutRequest]) {
        cutNotice = nil
        Task {
            let done = await library.splitPendantRecording(
                draft, at: requests, encounterGapMilliseconds: settings.encounterGapMilliseconds,
                job: settings.transcriptionChoice, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil
            )
            cutNotice = done ? "Cut into separate conversations. The new ones are in the Library, in time order." : (library.errorMessage ?? "Could not cut this recording.")
        }
    }

    private func merge(with other: LibraryRecording?, isNext: Bool) {
        guard let other else { return }
        cutNotice = nil
        Task {
            let done = await library.mergePendantRecordings(
                ids: [draft.id, other.id], encounterGapMilliseconds: settings.encounterGapMilliseconds,
                job: settings.transcriptionChoice, summaryBackend: settings.autoSummarize ? settings.summaryBackend : nil
            )
            guard done else { cutNotice = library.errorMessage ?? "Could not merge these recordings."; return }
            if isNext { cutNotice = "Merged with the next conversation." } else { dismiss() }
        }
    }

    private func copyMarkdown() {
        Exporting.copy(draft.markdown())
    }

    /// One part as plain text, so it reads well pasted into a message.
    private func copy(_ part: LibraryExportPart) {
        Exporting.copy(draft.export(part, plain: true, english: showEnglish))
    }

    private func save(_ part: LibraryExportPart?) {
        Exporting.save(name: part.map { "\(draft.title) - \($0.title)" } ?? draft.title) { plain in
            draft.export(part, plain: plain, english: showEnglish)
        }
    }

    private func copyButton(_ part: LibraryExportPart) -> some View {
        Button("Copy", systemImage: "doc.on.doc") { copy(part) }
            .buttonStyle(.borderless)
            .labelStyle(.titleAndIcon)
            .help("Copy \(part.title.lowercased()) as text")
    }

    private func showInFinder() {
        Task {
            if let url = await library.mediaURL(for: draft) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private func transcribe() {
        guard let template = settings.transcriptionChoice else { return }
        Task { await library.transcribe(draft, job: template) }
    }

    /// Asks first when the current summary is one the user edited, since a new one replaces it.
    private func summarize() {
        if draft.latestSummary?.isEditedByUser == true { confirmingResummarize = true } else { runSummary() }
    }

    private func runSummary() {
        guard let backend = settings.summaryBackend else { return }
        Task { await library.generateSummary(draft, backend: backend) }
    }
}

/// A name field that saves when you press Return or click away, and follows the stored name when it changes elsewhere.
struct SpeakerNameField: View {
    let name: String
    let save: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(name: String, save: @escaping (String) -> Void) {
        self.name = name
        self.save = save
        _text = State(initialValue: name)
    }

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onChange(of: name) { _, stored in if !focused { text = stored } }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != name { save(trimmed) }
    }
}
