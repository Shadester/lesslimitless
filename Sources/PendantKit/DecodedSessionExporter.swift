import Crypto
import Foundation

/// Metadata committed with a decoded WAV session. The source hash preserves the
/// supplied packet boundaries; it is not a hash of an inferred raw byte stream.
public struct DecodedSessionExportManifest: Codable, Equatable, Sendable {
    public let version: Int
    public let sessionID: String
    public let opusSHA256: String
    public let wavSHA256: String
    public let wavByteCount: Int

    public init(version: Int = 1, sessionID: String, opusSHA256: String, wavSHA256: String, wavByteCount: Int) {
        self.version = version
        self.sessionID = sessionID
        self.opusSHA256 = opusSHA256
        self.wavSHA256 = wavSHA256
        self.wavByteCount = wavByteCount
    }
}

public struct DecodedSessionExport: Equatable, Sendable {
    public let wavURL: URL
    public let manifestURL: URL
    public let manifest: DecodedSessionExportManifest

    public init(wavURL: URL, manifestURL: URL, manifest: DecodedSessionExportManifest) {
        self.wavURL = wavURL
        self.manifestURL = manifestURL
        self.manifest = manifest
    }
}

public enum DecodedSessionExporterError: Error, Equatable, Sendable {
    case noPackets
    case unsafeSessionID(String)
    case unsafeExportPath
    case decodeFailed
    case collision(sessionID: String, existingHash: String, incomingHash: String)
    case corruptExport(sessionID: String)
    case unknownSession(String)
}

/// One voice burst of an encounter: consecutive pages of the same device, session and run.
struct DecodedExportUnit {
    /// SHA-256 of the burst's packet-aligned Opus bytes: the same burst has the same key in every export.
    let key: String
    let packets: [Data]
    let sampleCount: Int
}

/// Where a burst sits inside an export's `audio.wav`, kept next to it as `units.json` so a later export of the same
/// burst can copy the audio instead of decoding it again.
struct DecodedExportUnitRecord: Codable, Equatable {
    let key: String
    let sampleStart: Int
    let sampleCount: Int
}

private struct DecodedExportUnitsFile: Codable {
    let version: Int
    let units: [DecodedExportUnitRecord]
}

/// Atomically exports packet-aligned Opus contributions as immutable local WAV.
/// It never attempts to recover packet boundaries from concatenated raw bytes.
///
/// The audio is decoded burst by burst and streamed to disk, so memory is bounded by the longest burst and a whole day
/// can be exported. A burst that an earlier export already holds is copied from it: a recording that grew only decodes
/// its new bursts, and a cut or merged recording decodes nothing.
public final class DecodedSessionExporter {
    /// Stops a runaway export before the WAV header's 4 GiB limit (about 37 hours of 16 kHz audio).
    static let maximumEncounterSamples = OpusDecoder.sampleRate * 3_600 * 36

    private let rootURL: URL
    private let lock = NSLock()
    private let decoder: ([Data]) throws -> [Float]

    /// `decoder` turns one burst's packets into samples; tests replace it to count decodes.
    public init(
        rootURL: URL,
        decoder: @escaping ([Data]) throws -> [Float] = {
            try OpusDecoder.decode(packets: $0, maximumInputBytes: 512 * 1_024 * 1_024, maximumOutputSamples: OpusDecoder.sampleRate * 3_600 * 12)
        }
    ) throws {
        self.rootURL = rootURL.standardizedFileURL
        self.decoder = decoder
        try FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        try validateDirectory(self.rootURL)
    }

    public convenience init(root: URL) throws { try self.init(rootURL: root) }

    @discardableResult
    public func export(_ session: PendantSessionManifest, sessionID: String) throws -> DecodedSessionExport {
        try validate(sessionID: sessionID)
        let packets = session.contributions.flatMap(\.encodedOpusBytes)
        guard !packets.isEmpty else { throw DecodedSessionExporterError.noPackets }
        guard packets.allSatisfy({ $0.count <= OpusDecoder.maximumPacketBytes }) else { throw DecodedSessionExporterError.decodeFailed }
        let incomingHash = RawOpusArchiveWriter.sha256Hex(packetAlignedData(packets))

        lock.lock(); defer { lock.unlock() }
        try validateDirectory(rootURL)
        let finalURL = rootURL.appendingPathComponent("\(sessionID).wav.export", isDirectory: true)
        if FileManager.default.fileExists(atPath: finalURL.path) {
            return try validateExisting(finalURL, sessionID: sessionID, incomingHash: incomingHash)
        }

        let units = try Self.units(of: session)
        let totalSamples = units.reduce(0) { $0 + $1.sampleCount }
        guard totalSamples > 0, totalSamples <= Self.maximumEncounterSamples else { throw DecodedSessionExporterError.decodeFailed }
        let known = knownUnits()

        let temporaryURL = rootURL.appendingPathComponent(".\(sessionID).\(UUID().uuidString).staging", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try FileManager.default.createDirectory(at: temporaryURL, withIntermediateDirectories: false)
        let writer = try StreamingWAVWriter(url: temporaryURL.appendingPathComponent("audio.wav"), totalSamples: totalSamples)
        var records: [DecodedExportUnitRecord] = []
        var written = 0
        do {
            for unit in units {
                if let copied = copiedPCM(of: unit, from: known) {
                    try writer.append(pcm16: copied)
                } else {
                    let pcm: [Float]
                    do { pcm = try decoder(unit.packets) } catch { throw DecodedSessionExporterError.decodeFailed }
                    guard pcm.count == unit.sampleCount else { throw DecodedSessionExporterError.decodeFailed }
                    try writer.append(samples: pcm)
                }
                records.append(DecodedExportUnitRecord(key: unit.key, sampleStart: written, sampleCount: unit.sampleCount))
                written += unit.sampleCount
            }
        } catch {
            writer.abandon()
            throw error
        }
        let finished = try writer.finish()
        let manifest = DecodedSessionExportManifest(
            sessionID: sessionID,
            opusSHA256: incomingHash,
            wavSHA256: finished.sha256,
            wavByteCount: finished.byteCount
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(manifest).write(to: temporaryURL.appendingPathComponent("manifest.json"), options: .atomic)
        try encoder.encode(DecodedExportUnitsFile(version: 1, units: records)).write(to: temporaryURL.appendingPathComponent("units.json"), options: .atomic)
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: finalURL)
        } catch {
            guard FileManager.default.fileExists(atPath: finalURL.path) else { throw error }
            return try validateExisting(finalURL, sessionID: sessionID, incomingHash: incomingHash)
        }
        return DecodedSessionExport(
            wavURL: finalURL.appendingPathComponent("audio.wav"),
            manifestURL: finalURL.appendingPathComponent("manifest.json"),
            manifest: manifest
        )
    }

    /// The export of this session if one exists and looks whole (its manifest is readable and the audio has the
    /// recorded length). Cheap: the audio is not read, so it can be asked for every recording on every sync.
    public func existingExport(sessionID: String) -> DecodedSessionExport? {
        guard (try? validate(sessionID: sessionID)) != nil else { return nil }
        let directory = rootURL.appendingPathComponent("\(sessionID).wav.export", isDirectory: true)
        let wavURL = directory.appendingPathComponent("audio.wav"), manifestURL = directory.appendingPathComponent("manifest.json")
        guard (try? validateDirectory(directory)) != nil, (try? rejectSymbolicLink(at: wavURL)) != nil, (try? rejectSymbolicLink(at: manifestURL)) != nil,
              let manifest = try? JSONDecoder().decode(DecodedSessionExportManifest.self, from: Data(contentsOf: manifestURL)),
              manifest.sessionID == sessionID,
              let size = (try? FileManager.default.attributesOfItem(atPath: wavURL.path))?[.size] as? NSNumber, size.intValue == manifest.wavByteCount
        else { return nil }
        return DecodedSessionExport(wavURL: wavURL, manifestURL: manifestURL, manifest: manifest)
    }

    @discardableResult
    public func write(session: PendantSessionManifest, sessionID: String) throws -> DecodedSessionExport {
        try export(session, sessionID: sessionID)
    }

    private func validateExisting(_ directory: URL, sessionID: String, incomingHash: String) throws -> DecodedSessionExport {
        try validateDirectory(directory)
        let wavURL = directory.appendingPathComponent("audio.wav")
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try rejectSymbolicLink(at: wavURL)
        try rejectSymbolicLink(at: manifestURL)
        let manifest = try JSONDecoder().decode(DecodedSessionExportManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.sessionID == sessionID else { throw DecodedSessionExporterError.corruptExport(sessionID: sessionID) }
        guard manifest.opusSHA256 == incomingHash else {
            throw DecodedSessionExporterError.collision(sessionID: sessionID, existingHash: manifest.opusSHA256, incomingHash: incomingHash)
        }
        guard let (byteCount, hash) = Self.hashOfFile(at: wavURL),
              manifest.wavByteCount == byteCount, manifest.wavSHA256 == hash else {
            throw DecodedSessionExporterError.corruptExport(sessionID: sessionID)
        }
        return DecodedSessionExport(wavURL: wavURL, manifestURL: manifestURL, manifest: manifest)
    }

    /// Length and SHA-256 of a file, read in pieces so a long recording is never held in memory.
    private static func hashOfFile(at url: URL) -> (Int, String)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total = 0
        while let chunk = try? handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            hasher.update(data: chunk)
            total += chunk.count
        }
        return (total, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Splits a session into bursts: consecutive contributions of the same device, session and run.
    static func units(of session: PendantSessionManifest) throws -> [DecodedExportUnit] {
        var groups: [[PendantSessionPageContribution]] = []
        for contribution in session.contributions where !contribution.encodedOpusBytes.isEmpty {
            let id = contribution.identity
            // Pages of a burst count up by one; a hole is a lost page, and the decoder starts over after it.
            if let last = groups.last?.last?.identity, last.deviceID == id.deviceID, last.sessionID == id.sessionID, last.runID == id.runID,
               id.sequence == last.sequence + 1 {
                groups[groups.count - 1].append(contribution)
            } else {
                groups.append([contribution])
            }
        }
        return try groups.map { group in
            let packets = group.flatMap(\.encodedOpusBytes)
            var samples = 0
            for packet in packets {
                guard let count = OpusDecoder.sampleCount(of: packet) else { throw DecodedSessionExporterError.decodeFailed }
                samples += count
            }
            return DecodedExportUnit(key: RawOpusArchiveWriter.sha256Hex(alignedData(packets)), packets: packets, sampleCount: samples)
        }
    }

    /// Bursts that earlier exports in this folder hold, by key: where their audio is and how long it is.
    private func knownUnits() -> [String: (wavURL: URL, record: DecodedExportUnitRecord)] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else { return [:] }
        var result: [String: (wavURL: URL, record: DecodedExportUnitRecord)] = [:]
        for folder in folders where folder.lastPathComponent.hasSuffix(".wav.export") && !folder.lastPathComponent.hasPrefix(".") {
            let wavURL = folder.appendingPathComponent("audio.wav")
            guard (try? rejectSymbolicLink(at: wavURL)) != nil,
                  let data = try? Data(contentsOf: folder.appendingPathComponent("units.json")),
                  let file = try? JSONDecoder().decode(DecodedExportUnitsFile.self, from: data), file.version == 1 else { continue }
            for record in file.units where result[record.key] == nil { result[record.key] = (wavURL, record) }
        }
        return result
    }

    /// The burst's 16-bit samples copied out of an earlier export, or nil when there is none or it does not fit.
    private func copiedPCM(of unit: DecodedExportUnit, from known: [String: (wavURL: URL, record: DecodedExportUnitRecord)]) -> Data? {
        guard let source = known[unit.key], source.record.sampleCount == unit.sampleCount,
              let handle = try? FileHandle(forReadingFrom: source.wavURL) else { return nil }
        defer { try? handle.close() }
        let start = UInt64(44 + source.record.sampleStart * 2), length = unit.sampleCount * 2
        guard let size = try? handle.seekToEnd(), size >= start + UInt64(length),
              (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.read(upToCount: length), data.count == length else { return nil }
        return data
    }

    private func packetAlignedData(_ packets: [Data]) -> Data { Self.alignedData(packets) }

    private static func alignedData(_ packets: [Data]) -> Data {
        var data = Data()
        for packet in packets {
            var length = UInt32(packet.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(packet)
        }
        return data
    }

    private func validate(sessionID: String) throws {
        guard !sessionID.isEmpty, sessionID != ".", sessionID != "..",
              sessionID.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0) }) else {
            throw DecodedSessionExporterError.unsafeSessionID(sessionID)
        }
    }

    private func validateDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw DecodedSessionExporterError.unsafeExportPath }
    }

    private func rejectSymbolicLink(at url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true else { throw DecodedSessionExporterError.unsafeExportPath }
    }
}
