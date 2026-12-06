import COpus
import Foundation
import XCTest
@testable import PendantKit

final class DecodedSessionExporterReuseTests: XCTestCase {
    func testStreamedWAVHasTheSameBytesAsWAVWriter() throws {
        let samples: [Float] = [0, 0.5, -0.5, 1, -1, 2, -3, .nan, .infinity, 0.123456] + (0..<70_000).map { Float(sin(Double($0) / 9)) * 0.7 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("streamed-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try StreamingWAVWriter(url: url, totalSamples: samples.count)
        try writer.append(samples: Array(samples[..<5]))
        try writer.append(samples: Array(samples[5...]))
        let finished = try writer.finish()
        let expected = try WAVWriter.pcm16Data(samples: samples)
        XCTAssertEqual(try Data(contentsOf: url), expected)
        XCTAssertEqual(finished.byteCount, expected.count)
        XCTAssertEqual(finished.sha256, RawOpusArchiveWriter.sha256Hex(expected))
    }

    func testAWriterThatGetsFewerSamplesThanPromisedFails() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("short-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try StreamingWAVWriter(url: url, totalSamples: 100)
        try writer.append(samples: [0, 0, 0])
        XCTAssertThrowsError(try writer.finish())
    }

    func testBurstsAreConsecutivePagesOfOneSession() throws {
        let a = try packets(count: 2, seed: 1), b = try packets(count: 1, seed: 2)
        let session = makeSession([("s1", a), ("s1", b), ("s2", b), ("s1", a)])
        let units = try DecodedSessionExporter.units(of: session)
        XCTAssertEqual(units.map(\.packets.count), [3, 1, 2])
        XCTAssertEqual(units.map(\.sampleCount), [3 * 320, 320, 2 * 320])
        XCTAssertEqual(try DecodedSessionExporter.units(of: session).map(\.key), units.map(\.key), "the key is stable")
        XCTAssertEqual(Set(units.map(\.key)).count, 3)
    }

    func testALostPageStartsANewUnitSoTheDecoderDoesNotRunOnAcrossTheHole() throws {
        let a = try packets(count: 1, seed: 1)
        func page(_ sequence: Int, _ packet: Data) -> PendantSessionPageContribution {
            PendantSessionPageContribution(
                identity: PendantPageIdentity(deviceID: "d", sessionID: "s", runID: "r", sequence: sequence, pageIndex: sequence),
                timestamp: UInt64(1_000 + sequence), encodedOpusBytes: [packet]
            )
        }
        let session = PendantSessionManifest(index: 0, contributions: [page(0, a[0]), page(1, a[0]), page(3, a[0]), page(4, a[0])], openingBoundary: nil, closingBoundary: nil)
        XCTAssertEqual(try DecodedSessionExporter.units(of: session).map(\.packets.count), [2, 2], "page 2 is missing")
    }

    func testAGrownEncounterDecodesOnlyItsNewBurstAndACutOrMergeDecodesNothing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let counter = DecodeCounter()
        let exporter = try DecodedSessionExporter(rootURL: root, decoder: counter.decode)
        let a = try packets(count: 3, seed: 1), b = try packets(count: 4, seed: 2), c = try packets(count: 2, seed: 3)

        let first = try exporter.export(makeSession([("s1", a), ("s2", b)]), sessionID: "enc1")
        XCTAssertEqual(counter.calls, 2)

        // The encounter grew by one burst: only that one is decoded, and the old audio is copied unchanged.
        let grown = try exporter.export(makeSession([("s1", a), ("s2", b), ("s3", c)]), sessionID: "enc2")
        XCTAssertEqual(counter.calls, 3)
        let firstPCM = try Data(contentsOf: first.wavURL).dropFirst(44), grownPCM = try Data(contentsOf: grown.wavURL).dropFirst(44)
        XCTAssertEqual(grownPCM.prefix(firstPCM.count), firstPCM)
        XCTAssertEqual(grownPCM.count, (3 + 4 + 2) * 320 * 2)

        // A cut: the second burst alone. Nothing is decoded, and the audio is the matching slice.
        let cut = try exporter.export(makeSession([("s2", b)]), sessionID: "enc3")
        XCTAssertEqual(counter.calls, 3)
        XCTAssertEqual(Data(try Data(contentsOf: cut.wavURL).dropFirst(44)), Data(firstPCM.dropFirst(3 * 320 * 2)))

        // A merge: bursts from two earlier exports joined in a new order.
        _ = try exporter.export(makeSession([("s3", c), ("s1", a)]), sessionID: "enc4")
        XCTAssertEqual(counter.calls, 3)

        // The exported file is a complete, valid WAV with matching hashes.
        let wav = try Data(contentsOf: cut.wavURL)
        XCTAssertEqual(cut.manifest.wavByteCount, wav.count)
        XCTAssertEqual(cut.manifest.wavSHA256, RawOpusArchiveWriter.sha256Hex(wav))
        XCTAssertEqual(try exporter.export(makeSession([("s2", b)]), sessionID: "enc3"), cut, "exporting again is idempotent")
    }

    func testAnExportWithoutUnitsOrWithWrongOnesIsDecodedAgain() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let counter = DecodeCounter()
        let exporter = try DecodedSessionExporter(rootURL: root, decoder: counter.decode)
        let a = try packets(count: 3, seed: 1)
        let first = try exporter.export(makeSession([("s1", a)]), sessionID: "enc1")
        let unitsURL = first.wavURL.deletingLastPathComponent().appendingPathComponent("units.json")

        try FileManager.default.removeItem(at: unitsURL) // an export made before units.json existed
        let second = try exporter.export(makeSession([("s1", a)]), sessionID: "enc2")
        XCTAssertEqual(counter.calls, 2)
        try FileManager.default.removeItem(at: second.wavURL.deletingLastPathComponent().appendingPathComponent("units.json"))

        let broken = #"{"version":1,"units":[{"key":"\#(try DecodedSessionExporter.units(of: makeSession([("s1", a)]))[0].key)","sampleStart":0,"sampleCount":5}]}"#
        try Data(broken.utf8).write(to: first.wavURL.deletingLastPathComponent().appendingPathComponent("units.json"))
        _ = try exporter.export(makeSession([("s1", a)]), sessionID: "enc3")
        XCTAssertEqual(counter.calls, 3, "a unit of the wrong length is not trusted")
    }

    func testAnExistingExportIsFoundWithoutReadingItsAudioAndATruncatedOneIsNot() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exporter = try DecodedSessionExporter(rootURL: root)
        XCTAssertNil(exporter.existingExport(sessionID: "enc1"))
        let made = try exporter.export(makeSession([("s1", try packets(count: 3, seed: 1))]), sessionID: "enc1")
        XCTAssertEqual(exporter.existingExport(sessionID: "enc1"), made)
        XCTAssertNil(exporter.existingExport(sessionID: "../enc1"))
        try Data(contentsOf: made.wavURL).prefix(100).write(to: made.wavURL)
        XCTAssertNil(exporter.existingExport(sessionID: "enc1"), "the audio is shorter than its manifest says")
    }

    func testABurstThatDecodesToTheWrongLengthFailsTheExport() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exporter = try DecodedSessionExporter(rootURL: root, decoder: { _ in [0, 0, 0] })
        XCTAssertThrowsError(try exporter.export(makeSession([("s1", try packets(count: 2, seed: 1))]), sessionID: "bad")) {
            XCTAssertEqual($0 as? DecodedSessionExporterError, .decodeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("bad.wav.export").path))
    }

    // MARK: helpers

    private final class DecodeCounter: @unchecked Sendable {
        private(set) var calls = 0
        lazy var decode: ([Data]) throws -> [Float] = { [unowned self] packets in
            calls += 1
            return try OpusDecoder.decode(packets: packets)
        }
    }

    private func makeSession(_ bursts: [(session: String, packets: [Data])]) -> PendantSessionManifest {
        var next: [String: Int] = [:] // pages of one session count up by one
        var contributions: [PendantSessionPageContribution] = []
        for (index, burst) in bursts.enumerated() {
            for (page, packet) in burst.packets.enumerated() {
                let sequence = next[burst.session, default: 0]
                next[burst.session] = sequence + 1
                contributions.append(PendantSessionPageContribution(
                    identity: PendantPageIdentity(deviceID: "d", sessionID: burst.session, runID: "r", sequence: sequence, pageIndex: sequence),
                    timestamp: UInt64(1_800_000_000_000 + index * 60_000 + page * 1_500), encodedOpusBytes: [packet]
                ))
            }
        }
        return PendantSessionManifest(index: 0, contributions: contributions, openingBoundary: nil, closingBoundary: nil)
    }

    /// `count` real 20 ms Opus packets of a tone that depends on `seed`.
    private func packets(count: Int, seed: Int) throws -> [Data] {
        var error: Int32 = 0
        guard let encoder = opus_encoder_create(16_000, 1, OPUS_APPLICATION_AUDIO, &error) else {
            throw NSError(domain: "DecodedSessionExporterReuseTests", code: Int(error))
        }
        defer { opus_encoder_destroy(encoder) }
        return try (0..<count).map { frame in
            let input = (0..<320).map { Float(sin(Double($0 + frame * 11) * .pi * 2 / Double(16 + seed * 5))) * 0.4 }
            var output = Array(repeating: UInt8.zero, count: OpusDecoder.maximumPacketBytes)
            let length = opus_encode_float(encoder, input, 320, &output, Int32(output.count))
            guard length > 0 else { throw NSError(domain: "DecodedSessionExporterReuseTests", code: Int(length)) }
            return Data(output.prefix(Int(length)))
        }
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExporterReuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
