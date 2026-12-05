import Combine
import CryptoKit
import Domain
import Foundation
import PendantKit
import Security

enum SummaryProviderKind: String, CaseIterable, Identifiable {
    case httpEndpoint
    case claudeCLI
    case codexCLI

    var id: Self { self }
    var title: String {
        switch self {
        case .httpEndpoint: "OpenAI-compatible endpoint"
        case .claudeCLI: "Claude CLI (subscription)"
        case .codexCLI: "Codex CLI (subscription)"
        }
    }
}

@MainActor
final class AppSettingsController: ObservableObject {
    @Published var whisperExecutablePath: String { didSet { defaults.set(whisperExecutablePath, forKey: Keys.whisperExecutable) } }
    @Published var whisperModelPath: String { didSet { defaults.set(whisperModelPath, forKey: Keys.whisperModel) } }
    @Published var transcriptionLanguage: TranscriptionLanguage { didSet { defaults.set(transcriptionLanguage.rawValue, forKey: Keys.transcriptionLanguage) } }
    @Published var llmEndpoint: String { didSet { defaults.set(llmEndpoint, forKey: Keys.llmEndpoint) } }
    @Published var llmModel: String { didSet { defaults.set(llmModel, forKey: Keys.llmModel) } }
    @Published var autoSummarize: Bool { didSet { defaults.set(autoSummarize, forKey: Keys.autoSummarize) } }
    @Published var summaryProviderKind: SummaryProviderKind { didSet { defaults.set(summaryProviderKind.rawValue, forKey: Keys.summaryProviderKind) } }
    @Published var claudeExecutablePath: String { didSet { defaults.set(claudeExecutablePath, forKey: Keys.claudeExecutable) } }
    @Published var codexExecutablePath: String { didSet { defaults.set(codexExecutablePath, forKey: Keys.codexExecutable) } }
    @Published var providerKeyDraft = ""
    @Published private(set) var statusMessage: String?
    @Published private(set) var isDownloadingModel = false

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let whisperExecutable = "LessLimitless.whisperExecutable"
        static let whisperModel = "LessLimitless.whisperModel"
        static let transcriptionLanguage = "LessLimitless.transcriptionLanguage"
        static let llmEndpoint = "LessLimitless.llmEndpoint"
        static let llmModel = "LessLimitless.llmModel"
        static let autoSummarize = "LessLimitless.autoSummarize"
        static let summaryProviderKind = "LessLimitless.summaryProviderKind"
        static let claudeExecutable = "LessLimitless.claudeExecutable"
        static let codexExecutable = "LessLimitless.codexExecutable"
        static let providerKeyAccount = "optional-llm-api-key"
        static let service = "app.lesslimitless"
    }

    init() {
        let savedExecutable = defaults.string(forKey: Keys.whisperExecutable)
        whisperExecutablePath = (savedExecutable?.isEmpty == false ? savedExecutable : nil) ?? Self.bundledWhisperExecutablePath ?? ""
        // The saved path can point at a model that no longer ships (e.g. the
        // .en model this build replaced) — fall back to the bundled default
        // rather than silently failing every transcription.
        let savedModel = defaults.string(forKey: Keys.whisperModel)
            .flatMap { FileManager.default.isReadableFile(atPath: $0) ? $0 : nil }
        whisperModelPath = savedModel ?? Self.bundledWhisperModelPath ?? ""
        transcriptionLanguage = defaults.string(forKey: Keys.transcriptionLanguage).flatMap(TranscriptionLanguage.init) ?? .auto
        llmEndpoint = defaults.string(forKey: Keys.llmEndpoint) ?? "http://localhost:11434/v1/chat/completions"
        llmModel = defaults.string(forKey: Keys.llmModel) ?? ""
        // Summaries now also produce a title and a todo list, and no recording
        // is ever sent anywhere until a provider is actually configured below
        // (llmConfiguration/CLI resolution stays nil otherwise) — so defaulting
        // on costs nothing for an unconfigured install.
        autoSummarize = defaults.object(forKey: Keys.autoSummarize) as? Bool ?? true
        summaryProviderKind = defaults.string(forKey: Keys.summaryProviderKind).flatMap(SummaryProviderKind.init) ?? .httpEndpoint
        let savedClaude = defaults.string(forKey: Keys.claudeExecutable)
        claudeExecutablePath = (savedClaude?.isEmpty == false ? savedClaude : nil) ?? Self.resolveExecutable("claude") ?? ""
        let savedCodex = defaults.string(forKey: Keys.codexExecutable)
        codexExecutablePath = (savedCodex?.isEmpty == false ? savedCodex : nil) ?? Self.resolveExecutable("codex") ?? ""
        providerKeyDraft = Keychain.value(service: Keys.service, account: Keys.providerKeyAccount) ?? ""
    }

    func saveProviderKey() {
        do {
            try Keychain.save(providerKeyDraft, service: Keys.service, account: Keys.providerKeyAccount)
            statusMessage = "Provider key saved in Keychain"
        } catch {
            statusMessage = "Could not save provider key"
        }
    }
    var llmConfiguration: OptionalLLMConfiguration? {
        guard let endpoint = URL(string: llmEndpoint), !llmModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return OptionalLLMConfiguration(endpoint: endpoint, model: llmModel, apiKey: providerKeyDraft.isEmpty ? nil : providerKeyDraft)
    }

    /// The backend `generateSummary` should use, or nil when the selected
    /// provider isn't configured/installed. GUI apps launched from Finder don't
    /// inherit a login shell's PATH, so CLI paths are resolved once at launch
    /// (`resolveExecutable`) and can be overridden here like the whisper paths.
    var summaryBackend: (any SummaryBackend)? {
        switch summaryProviderKind {
        case .httpEndpoint:
            guard let configuration = llmConfiguration else { return nil }
            return HTTPSummaryBackend(configuration: configuration)
        case .claudeCLI:
            guard !claudeExecutablePath.isEmpty else { return nil }
            return CLISummaryBackend(tool: .claude, executableURL: URL(fileURLWithPath: claudeExecutablePath))
        case .codexCLI:
            guard !codexExecutablePath.isEmpty else { return nil }
            return CLISummaryBackend(tool: .codex, executableURL: URL(fileURLWithPath: codexExecutablePath))
        }
    }

    private static func resolveExecutable(_ name: String) -> String? {
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let searchDirectories = envPath.split(separator: ":").map(String.init)
            + ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return searchDirectories
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var transcriptionJobTemplate: LocalTranscriptionJob? {
        guard !whisperExecutablePath.isEmpty, !whisperModelPath.isEmpty else { return nil }
        let executable = URL(fileURLWithPath: whisperExecutablePath)
        let model = URL(fileURLWithPath: whisperModelPath)
        // VAD deliberately not wired in: whisper.cpp's --vad reliably segfaults on
        // real pendant audio (upstream bug, e.g. ggml-org/whisper.cpp#3595) when a
        // stretch has no detected speech. -mc 0 below already fixes the more common
        // hallucination loop; re-enable vadModelURL once that's fixed upstream.
        return LocalTranscriptionJob.whisperCPP(
            executableURL: executable,
            modelURL: model,
            audioURL: URL(fileURLWithPath: "/placeholder.wav"),
            additionalArguments: ["-l", transcriptionLanguage.whisperCode]
        )
    }

    /// The whisper.cpp CLI bundled into Contents/Resources by scripts/build-macos.sh, if present.
    static var bundledWhisperExecutablePath: String? {
        Bundle.main.url(forResource: "whisper-cli", withExtension: nil)?.path
    }

    /// The whisper.cpp model bundled into Contents/Resources/models by scripts/build-macos.sh, if present.
    static var bundledWhisperModelPath: String? {
        Bundle.main.url(forResource: "ggml-small", withExtension: "bin", subdirectory: "models")?.path
    }

    private static let mediumModelDestination: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LessLimitless/models/ggml-medium.bin")
    }()

    var hasDownloadedMediumModel: Bool {
        FileManager.default.isReadableFile(atPath: Self.mediumModelDestination.path)
    }

    /// SHA256 of the `ggml-medium.bin` blob currently published at the URL below
    /// (huggingface.co/ggerganov/whisper.cpp, `main`). Pinned so a truncated
    /// download, a CDN error page served with a 200, or a silently swapped
    /// upstream file gets rejected instead of installed as the active model.
    /// Update this alongside the URL if the model is ever intentionally bumped.
    private static let mediumModelSHA256 = "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"

    /// The bundled `small` model hallucinates non-Latin gibberish on noisy/silent
    /// pendant audio more than `medium` does (confirmed by direct A/B testing on
    /// real recordings). `droppingNonLatinGibberish` catches most of the residual
    /// cases either model produces, but medium is a real quality step up for users
    /// who want it — offered here instead of bundling it by default, since it
    /// nearly triples the app's download size (465 MB -> 1.5 GB).
    func downloadMediumModel() async {
        guard !isDownloadingModel else { return }
        if hasDownloadedMediumModel {
            whisperModelPath = Self.mediumModelDestination.path
            statusMessage = "Medium model selected"
            return
        }
        isDownloadingModel = true
        statusMessage = "Downloading medium model (~1.5 GB, this can take a while)…"
        defer { isDownloadingModel = false }
        do {
            let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin")!
            let (tempURL, response) = try await URLSession.shared.download(from: source)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                try? FileManager.default.removeItem(at: tempURL)
                statusMessage = "Could not download the medium model"
                return
            }
            guard try Self.sha256(ofFileAt: tempURL) == Self.mediumModelSHA256 else {
                try? FileManager.default.removeItem(at: tempURL)
                statusMessage = "Downloaded model failed verification, try again"
                return
            }
            try FileManager.default.createDirectory(at: Self.mediumModelDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: Self.mediumModelDestination)
            try FileManager.default.moveItem(at: tempURL, to: Self.mediumModelDestination)
            whisperModelPath = Self.mediumModelDestination.path
            statusMessage = "Medium model downloaded and selected"
        } catch {
            statusMessage = "Could not download the medium model"
        }
    }

    private static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
private enum Keychain {
    static func value(service: String, account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String, service: String, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = Data(value.utf8)
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        } else if status != errSecSuccess {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
