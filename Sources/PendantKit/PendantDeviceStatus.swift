import Foundation

/// What the pendant reports about itself in a `DeviceStatus` message.
public struct PendantDeviceStatus: Equatable, Sendable {
    public enum Recording: Equatable, Sendable {
        case notRecording
        /// Capturing audio now.
        case recording
        /// Armed and waiting for speech.
        case listening
    }

    /// Capture-page capacity and free pages, when the pendant reported its storage.
    public let totalPages: Int?
    public let freePages: Int?
    public let recording: Recording?

    public init(totalPages: Int? = nil, freePages: Int? = nil, recording: Recording? = nil) {
        self.totalPages = totalPages
        self.freePages = freePages
        self.recording = recording
    }

    public var usedPages: Int? {
        guard let totalPages, let freePages, totalPages >= freePages else { return nil }
        return totalPages - freePages
    }
}

/// Reads the `DeviceStatus` (field 5) out of a reassembled `PendantAllMsg`. It only reads.
public enum PendantDeviceStatusParser {
    public static func decode(from pendantAllMessage: Data) -> PendantDeviceStatus? {
        let limit = PendantWire.maximumPayloadBytes
        var reader = ProtobufReader(pendantAllMessage)
        do {
            while !reader.isAtEnd {
                let key = try reader.readVarint()
                let wireType = UInt8(key & 7)
                if key >> 3 == 5, wireType == 2 {
                    return try decodeStatus(reader.readBytes(maximum: limit), limit: limit)
                }
                try reader.skip(wireType: wireType, maximumLength: limit)
            }
        } catch {}
        return nil
    }

    private static func decodeStatus(_ data: Data, limit: Int) throws -> PendantDeviceStatus {
        var reader = ProtobufReader(data)
        var storage: (total: Int?, free: Int)?
        var recording: PendantDeviceStatus.Recording?
        while !reader.isAtEnd {
            let key = try reader.readVarint()
            let wireType = UInt8(key & 7)
            switch (key >> 3, wireType) {
            case (5, 2): storage = try decodeStorage(reader.readBytes(maximum: limit), limit: limit)
            case (7, 2): recording = try decodeRecording(reader.readBytes(maximum: limit), limit: limit)
            default: try reader.skip(wireType: wireType, maximumLength: limit)
            }
        }
        return PendantDeviceStatus(totalPages: storage?.total, freePages: storage.map(\.free), recording: recording)
    }

    /// protobuf3 leaves zero off the wire: an absent free-page count means 0 (full), but an
    /// absent total means the pendant did not say, so nothing is reported.
    private static func decodeStorage(_ data: Data, limit: Int) throws -> (total: Int?, free: Int) {
        var reader = ProtobufReader(data)
        var free: UInt64 = 0
        var total: UInt64?
        while !reader.isAtEnd {
            let key = try reader.readVarint()
            let wireType = UInt8(key & 7)
            switch (key >> 3, wireType) {
            case (4, 0): free = try reader.readVarint()
            case (5, 0): total = try reader.readVarint()
            default: try reader.skip(wireType: wireType, maximumLength: limit)
            }
        }
        guard let total, total > 0, total <= UInt64(Int32.max), free <= UInt64(Int32.max) else { return (nil, 0) }
        return (Int(total), Int(free))
    }

    private static func decodeRecording(_ data: Data, limit: Int) throws -> PendantDeviceStatus.Recording? {
        var reader = ProtobufReader(data)
        var state: UInt64 = 0
        while !reader.isAtEnd {
            let key = try reader.readVarint()
            let wireType = UInt8(key & 7)
            if key >> 3 == 1, wireType == 0 { state = try reader.readVarint() } else { try reader.skip(wireType: wireType, maximumLength: limit) }
        }
        switch state {
        case 0: return .notRecording
        case 1: return .recording
        case 2: return .listening
        default: return nil
        }
    }
}
