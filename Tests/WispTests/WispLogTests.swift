import Foundation
import Testing
@testable import WispCore

@Suite("WispLog")
struct WispLogTests {
    @Test("Appends single-line entries and rotates when exceeding maxBytes")
    func appendsAndRotatesLogFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-log-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("wisp.log")
        let sink = RollingLogFileSink(fileURL: logURL, maxBytes: 120)

        sink.append(level: .error, category: .imap, message: "line1\nwith newline")
        sink.flush()

        let firstContents = try String(contentsOf: logURL, encoding: .utf8)
        #expect(firstContents.contains("[ERROR] [imap] line1 with newline"))

        sink.append(level: .info, category: .sync, message: String(repeating: "x", count: 100))
        sink.flush()

        let rotatedURL = logURL.appendingPathExtension("1")
        #expect(FileManager.default.fileExists(atPath: rotatedURL.path))
        let secondContents = try String(contentsOf: logURL, encoding: .utf8)
        #expect(secondContents.contains("[INFO] [sync] "))
    }
}
