import Domain
import PendantKit
import SwiftUI

/// One question about the whole library: the matching moments, or (if turned on in Settings) an answer written by
/// the summary provider with links to where it came from.
struct AskView: View {
    @EnvironmentObject private var library: LibraryController
    @EnvironmentObject private var settings: AppSettingsController
    @State private var question = ""
    @State private var answer: LibraryQuestion.Answer?
    @State private var moments: [LibraryQuestion.Source] = []
    @State private var message: String?
    @State private var isAsking = false
    @FocusState private var questionFocused: Bool

    private var canAsk: Bool {
        !isAsking && !question.trimmingCharacters(in: .whitespaces).isEmpty
            && (!settings.askUsesProvider || settings.summaryBackend != nil)
    }

    private var privacyNote: String {
        if !settings.askUsesProvider { return "Searches on this Mac. For written answers, turn them on in Settings." }
        if settings.summaryBackend == nil { return "Set up a summary provider in Settings to ask questions." }
        let destination = settings.summaryPrivacyStatus.text
        return destination == "Local only"
            ? "The text stays on this Mac."
            : "Summaries, notes and matching transcript lines are sent to your summary provider (\(destination))."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        TextField(settings.askUsesProvider ? "What did we decide about…?" : "Words to look for", text: $question)
                            .textFieldStyle(.roundedBorder)
                            .focused($questionFocused)
                            .onSubmit(ask)
                        if isAsking { ProgressView().controlSize(.small) }
                        Button(settings.askUsesProvider ? "Ask" : "Find", action: ask).disabled(!canAsk)
                    }
                    Text(privacyNote).font(.caption).foregroundStyle(.secondary)
                    if let message { Text(message).foregroundStyle(.secondary) }
                    ForEach(moments) { moment in
                        NavigationLink(value: TaskSource(recordingID: moment.recordingID, segmentID: moment.segmentID)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(moment.title) · \(moment.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(moment.excerpt ?? "").lineLimit(3).multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if let answer {
                        Text(answer.text).textSelection(.enabled)
                        if !answer.sources.isEmpty {
                            Text("Sources").font(.headline)
                            ForEach(answer.sources) { source in
                                NavigationLink(value: TaskSource(recordingID: source.recordingID, segmentID: source.segmentID)) {
                                    Text("[\(source.id)] \(source.title) · \(source.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                }.buttonStyle(.link)
                            }
                        }
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding()
            }
            .navigationTitle("Ask")
            .navigationDestination(for: TaskSource.self) { source in
                if let recording = library.recordings.first(where: { $0.id == source.recordingID }) {
                    LibraryDetailView(recording: recording, jumpTo: source.segmentID)
                }
            }
            .onAppear { questionFocused = true }
        }
    }

    private func ask() {
        guard canAsk else { return }
        isAsking = true
        message = nil
        answer = nil
        moments = []
        let backend = settings.askUsesProvider ? settings.summaryBackend : nil
        Task {
            guard let backend else {
                moments = LibraryQuestion.moments(for: question, in: await library.allRecordings())
                if moments.isEmpty { message = "Nothing matches those words." }
                isAsking = false
                return
            }
            do {
                answer = try await LibraryQuestion.ask(question, of: await library.allRecordings(), backend: backend)
                if answer == nil { message = "There is nothing to answer from yet. Transcribe or summarize a recording first." }
            } catch {
                message = "The question could not be answered. Check the summary provider in Settings."
            }
            isAsking = false
        }
    }
}
