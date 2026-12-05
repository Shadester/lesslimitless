import Foundation
import XCTest
@testable import PendantKit

final class CLISummaryBackendTests: XCTestCase {
    /// A CLI that never reads stdin must hit the timeout even when the
    /// transcript is larger than the pipe buffer.
    func testTimesOutWhenCLINeverReadsStdin() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("fake-cli-\(UUID().uuidString)")
        try "#!/bin/sh\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let backend = CLISummaryBackend(tool: .claude, executableURL: script, timeout: 1)
        do {
            _ = try await backend.complete(system: "s", transcript: String(repeating: "x", count: 1_000_000))
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? SummaryBackendError, .timedOut)
        }
    }

    func testEarlyExitWithoutReadingStdinSurfacesAsProcessFailed() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("fake-cli-\(UUID().uuidString)")
        try "#!/bin/sh\necho auth >&2\nexit 3\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let backend = CLISummaryBackend(tool: .claude, executableURL: script, timeout: 10)
        do {
            _ = try await backend.complete(system: "s", transcript: String(repeating: "x", count: 1_000_000))
            XCTFail("expected failure")
        } catch {
            guard case .processFailed(let status, _) = error as? SummaryBackendError else { return XCTFail("\(error)") }
            XCTAssertEqual(status, 3)
        }
    }
}
