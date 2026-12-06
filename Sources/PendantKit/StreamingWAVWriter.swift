import Crypto
import Foundation

/// Writes a 16-bit PCM WAV whose length is known in advance, a piece at a time, so a day of audio never has to be in
/// memory at once. The bytes are the same as `WAVWriter.pcm16Data` would give for the same samples. It also keeps a
/// running SHA-256 of everything written.
final class StreamingWAVWriter {
    private let handle: FileHandle
    private var hasher = SHA256()
    private let expectedBytes: Int
    private(set) var byteCount = 0

    init(url: URL, totalSamples: Int, sampleRate: Int = OpusDecoder.sampleRate, channels: Int = OpusDecoder.channels) throws {
        let payload = totalSamples * 2 * channels
        guard totalSamples >= 0, payload <= Int(UInt32.max) - 36 else { throw WAVWriter.Error.fileTooLarge }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw DecodedSessionExporterError.unsafeExportPath }
        handle = try FileHandle(forWritingTo: url)
        expectedBytes = 44 + payload
        try write(Self.header(payloadBytes: payload, sampleRate: sampleRate, channels: channels))
    }

    func append(samples: [Float]) throws {
        var index = 0
        while index < samples.count {
            let end = Swift.min(samples.count, index + 1 << 16)
            let chunk = samples[index..<end].map { WAVWriter.pcm16Value($0).littleEndian }
            try write(chunk.withUnsafeBytes { Data($0) })
            index = end
        }
    }

    /// Already-converted 16-bit little-endian samples, for audio copied from an earlier export.
    func append(pcm16 data: Data) throws { try write(data) }

    /// Closes the file; fails when the number of samples written is not the number promised.
    func finish() throws -> (byteCount: Int, sha256: String) {
        defer { try? handle.close() }
        guard byteCount == expectedBytes else { throw DecodedSessionExporterError.decodeFailed }
        return (byteCount, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    func abandon() { try? handle.close() }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        hasher.update(data: data)
        byteCount += data.count
    }

    private static func header(payloadBytes: Int, sampleRate: Int, channels: Int) -> Data {
        func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
        func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8((value >> (8 * $0)) & 0xFF) } }
        var bytes: [UInt8] = Array("RIFF".utf8) + le32(36 + payloadBytes) + Array("WAVEfmt ".utf8) + le32(16) + le16(1) + le16(channels)
        bytes += le32(sampleRate) + le32(sampleRate * channels * 2) + le16(channels * 2) + le16(16)
        bytes += Array("data".utf8) + le32(payloadBytes)
        return Data(bytes)
    }
}
