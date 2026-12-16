import Foundation
import XCTest
@testable import PendantKit

final class PendantDeviceStatusTests: XCTestCase {
    private func varint(_ field: UInt64, _ value: UInt64) -> Data {
        var data = Data()
        ProtobufWire.appendVarintField(field, value: value, to: &data)
        return data
    }

    private func bytes(_ field: UInt64, _ value: Data) -> Data {
        var data = Data()
        ProtobufWire.appendBytesField(field, value: value, to: &data)
        return data
    }

    /// A `PendantAllMsg` carrying a `DeviceStatus` (field 5) with the given parts.
    private func message(storage: Data? = nil, recording: Data? = nil) -> Data {
        var status = Data()
        if let storage { status += bytes(5, storage) }
        if let recording { status += bytes(7, recording) }
        return bytes(5, status)
    }

    func testReadsStorageAndRecordingState() throws {
        let storage = varint(1, 10) + varint(2, 99) + varint(4, 1_000) + varint(5, 4_000)
        let recording = varint(1, 2) + varint(3, 5)
        let status = try XCTUnwrap(PendantDeviceStatusParser.decode(from: message(storage: storage, recording: recording)))
        XCTAssertEqual(status.totalPages, 4_000)
        XCTAssertEqual(status.freePages, 1_000)
        XCTAssertEqual(status.usedPages, 3_000)
        XCTAssertEqual(status.recording, .listening)
    }

    func testStoredRangeRequiresBothBoundsAndExactUsage() throws {
        let usage = varint(4, 2843) + varint(5, 4000)
        func range(_ bounds: Data) -> ClosedRange<Int>? {
            PendantDeviceStatusParser.decode(from: message(storage: bounds + usage))?.storedRange
        }
        let first = varint(1, 25109)
        let last = varint(2, 26265)
        XCTAssertEqual(range(first + last), 25109...26265)
        XCTAssertNil(range(first))
        XCTAssertNil(range(last))
        XCTAssertNil(range(first + varint(2, 26266)))
        XCTAssertNil(range(first + varint(2, 5)))
        XCTAssertNil(range(first + first + last))
        XCTAssertNil(range(first + varint(2, UInt64.max)))
    }

    func testAbsentFreePagesMeansFullButAbsentTotalMeansUnknown() throws {
        // protobuf3 leaves zero off the wire: no free-page field, with a known total, is a full pendant.
        let full = try XCTUnwrap(PendantDeviceStatusParser.decode(from: message(storage: varint(5, 4_000))))
        XCTAssertEqual(full.freePages, 0)
        XCTAssertEqual(full.usedPages, 4_000)
        // No total: the pendant did not say, so nothing is claimed about usage.
        let unknown = try XCTUnwrap(PendantDeviceStatusParser.decode(from: message(storage: varint(4, 7))))
        XCTAssertNil(unknown.usedPages)
    }

    func testAbsentRecordingStateMeansNotRecordingButNoRecordingMessageMeansUnknown() throws {
        let off = try XCTUnwrap(PendantDeviceStatusParser.decode(from: message(recording: varint(3, 5))))
        XCTAssertEqual(off.recording, .notRecording)
        let unknown = try XCTUnwrap(PendantDeviceStatusParser.decode(from: message(storage: varint(5, 10))))
        XCTAssertNil(unknown.recording)
    }

    func testOtherMessagesAndGarbageAreIgnored() {
        XCTAssertNil(PendantDeviceStatusParser.decode(from: bytes(2, Data([1, 2, 3]))), "a storage buffer is not a status")
        XCTAssertNil(PendantDeviceStatusParser.decode(from: Data([0xff, 0xff, 0xff])))
        XCTAssertNil(PendantDeviceStatusParser.decode(from: Data()))
    }
}
