import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The whisper.cpp models the app can download. The binary ships inside the
/// app; models are fetched on demand so the download stays small.
public enum WhisperModel: String, CaseIterable, Identifiable, Sendable {
    case small, large

    public var id: Self { self }
    /// `large` is large-v3-turbo: near large-v3 quality at half the size.
    public var fileName: String { self == .large ? "ggml-large-v3-turbo.bin" : "ggml-\(rawValue).bin" }
    public var title: String { rawValue.capitalized }
    public var summary: String {
        switch self {
        case .small: "Fastest. More mistakes on noise."
        case .large: "Most accurate. Slower, bigger download."
        }
    }
    public var url: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")! }
    public var sizeLabel: String {
        switch self {
        case .small: "~466 MB"
        case .large: "~1.6 GB"
        }
    }

    /// SHA256 of the blob currently published at `url` (huggingface.co/ggerganov/whisper.cpp,
    /// `main`). Pinned so a truncated download, a CDN error page served with a 200, or a
    /// silently swapped upstream file is rejected instead of installed. Update alongside the
    /// URL if a model is ever intentionally bumped.
    public var sha256: String {
        switch self {
        case .small: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
        case .large: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
        }
    }
}

public extension WhisperModel {
    /// whisper.cpp built with Core ML looks for this folder next to the model and, when it finds it, runs the encoder on
    /// the Neural Engine (about twice as fast overall). Without it, the GPU is used as before.
    var encoderFolderName: String { fileName.replacingOccurrences(of: ".bin", with: "-encoder.mlmodelc") }
    var encoderURL: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(encoderFolderName).zip")! }
    var encoderSizeLabel: String {
        switch self {
        case .small: "~163 MB"
        case .large: "~1.2 GB"
        }
    }

    /// SHA256 of the encoder zip published at `encoderURL`, pinned like the model's.
    var encoderSHA256: String {
        switch self {
        case .small: "de43fb9fed471e95c19e60ae67575c2bf09e8fb607016da171b06ddad313988b"
        case .large: "84bedfe895bd7b5de6e8e89a0803dfc5addf8c0c5bc4c937451716bf7cf7988a"
        }
    }
}

public enum WhisperModelError: Error, Equatable, Sendable {
    case badResponse
    case checksumMismatch
    case badEncoderArchive
}

/// Where downloaded models live and how they get there.
public struct WhisperModelStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func url(for model: WhisperModel) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    public func isInstalled(_ model: WhisperModel) -> Bool {
        FileManager.default.isReadableFile(atPath: url(for: model).path)
    }

    /// The best installed model: bigger models hallucinate less on noise, so they win.
    public func bestInstalled() -> WhisperModel? {
        WhisperModel.allCases.reversed().first(where: isInstalled)
    }

    /// Verifies a finished download and moves it into place. The file is deleted
    /// either way, so a bad download never lingers in temp.
    public func install(downloadedFile file: URL, as model: WhisperModel) throws {
        guard try Self.sha256(ofFileAt: file) == model.sha256 else {
            try? FileManager.default.removeItem(at: file)
            throw WhisperModelError.checksumMismatch
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = url(for: model)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
    }

    public func encoderURL(for model: WhisperModel) -> URL {
        directory.appendingPathComponent(model.encoderFolderName, isDirectory: true)
    }

    public func isEncoderInstalled(_ model: WhisperModel) -> Bool {
        FileManager.default.fileExists(atPath: encoderURL(for: model).appendingPathComponent("coremldata.bin").path)
    }

    /// Downloads the Core ML encoder of `model`, reporting 0...1 progress, then verifies and installs it.
    public func downloadEncoder(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        let file = try await Self.fetch(model.encoderURL, progress: progress)
        try installEncoder(downloadedFile: file, as: model)
    }

    /// Verifies an encoder zip, unpacks it and puts the folder next to the model, replacing an older one. The zip is
    /// deleted either way, and the folder only appears once it is whole.
    public func installEncoder(downloadedFile file: URL, as model: WhisperModel, sha256: String? = nil) throws {
        defer { try? FileManager.default.removeItem(at: file) }
        guard try Self.sha256(ofFileAt: file) == (sha256 ?? model.encoderSHA256) else { throw WhisperModelError.checksumMismatch }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".encoder-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", "-o", file.path, "-x", "__MACOSX/*", "-d", staging.path]
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()

        let unpacked = staging.appendingPathComponent(model.encoderFolderName, isDirectory: true)
        guard unzip.terminationStatus == 0, fm.fileExists(atPath: unpacked.appendingPathComponent("coremldata.bin").path) else {
            throw WhisperModelError.badEncoderArchive
        }
        let destination = encoderURL(for: model)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: unpacked, to: destination)
    }

    /// Downloads `model`, reporting 0...1 progress, then verifies and installs it.
    public func download(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        let file = try await Self.fetch(model.url, progress: progress)
        try install(downloadedFile: file, as: model)
    }

    /// Downloads `url` to a temporary file and returns it, reporting 0...1 progress as bytes arrive.
    /// Progress needs a session-level delegate: URLSession's async `download(from:delegate:)` never
    /// calls `didWriteData`, so a bar driven through it stays at zero for the whole download.
    static func fetch(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await DownloadObserver(progress).download(from: url)
    }

    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Owns one download: reports progress, moves the finished file out of URLSession's temporary
/// location (which is deleted when the delegate call returns), and resumes the caller exactly once.
private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func download(from url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                lock.lock()
                self.continuation = continuation
                self.task = task
                lock.unlock()
                task.resume()
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            lock.lock(); let task = self.task; lock.unlock()
            task?.cancel()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock(); let continuation = self.continuation; self.continuation = nil; lock.unlock()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { report(min(1, Double(written) / Double(expected))) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(.failure(WhisperModelError.badResponse))
            return
        }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("whisper-model-\(UUID().uuidString).download")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            report(1)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
}
