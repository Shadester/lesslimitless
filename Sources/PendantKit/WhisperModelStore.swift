import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The whisper.cpp models the app can download. The binary ships inside the
/// app; models are fetched on demand so the download stays small.
public enum WhisperModel: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    public var id: Self { self }
    /// `large` is large-v3-turbo: near large-v3 quality at half the size.
    public var fileName: String { self == .large ? "ggml-large-v3-turbo.bin" : "ggml-\(rawValue).bin" }
    public var title: String { rawValue.capitalized }
    public var summary: String {
        switch self {
        case .small: "Fastest. Good for clear speech; more mistakes on noise and quiet audio."
        case .medium: "Noticeably more accurate, slower."
        case .large: "Best accuracy (v3 turbo), slowest and largest."
        }
    }
    public var url: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")! }
    public var sizeLabel: String {
        switch self {
        case .small: "~466 MB"
        case .medium: "~1.5 GB"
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
        case .medium: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
        case .large: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
        }
    }
}

public enum WhisperModelError: Error, Equatable, Sendable {
    case badResponse
    case checksumMismatch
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

    /// Downloads `model`, reporting 0...1 progress, then verifies and installs it.
    public func download(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        let observer = ProgressObserver(progress)
        let (file, response) = try await URLSession.shared.download(from: model.url, delegate: observer)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw WhisperModelError.badResponse
        }
        try install(downloadedFile: file, as: model)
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

private final class ProgressObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { report(Double(written) / Double(expected)) }
    }

    // Required by the protocol; the async `download` API hands back the file itself.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
