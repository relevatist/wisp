import Foundation
import os

public enum WispLogCategory: String, Sendable {
    case imap
    case smtp
    case sync
    case triage
    case compose
    case storage
    case autoconfig
    case ui
}

public enum WispLogLevel: String, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

/// Lightweight structured logger writing to OSLog (`com.relevatist.wisp`) and a rolling file at
/// `~/Library/Logs/Wisp/wisp.log`. Never log passwords, tokens, or message bodies.
public enum WispLog {
    public static let subsystem = "com.relevatist.wisp"

    public static var logFileURL: URL {
        defaultSink.fileURL
    }

    private static let defaultSink = RollingLogFileSink(
        fileURL: Self.defaultLogFileURL(),
        maxBytes: 2 * 1024 * 1024
    )

    private static func defaultLogFileURL() -> URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Wisp", isDirectory: true)
        return base.appendingPathComponent("wisp.log", isDirectory: false)
    }

    public static func debug(_ category: WispLogCategory, _ message: String) {
        log(.debug, category: category, message: message)
    }

    public static func info(_ category: WispLogCategory, _ message: String) {
        log(.info, category: category, message: message)
    }

    public static func warning(_ category: WispLogCategory, _ message: String) {
        log(.warning, category: category, message: message)
    }

    public static func error(_ category: WispLogCategory, _ message: String) {
        log(.error, category: category, message: message)
    }

    private static let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        let name = ProcessInfo.processInfo.processName
        return env["XCTestConfigurationFilePath"] != nil
            || env["SWIFT_TESTING_ENABLED"] != nil
            || name.hasSuffix("xctest")
            || name.contains("PackageTests")
            || name == "swiftpm-testing-helper"
    }()

    private static func log(_ level: WispLogLevel, category: WispLogCategory, message: String) {
        let logger = Logger(subsystem: subsystem, category: category.rawValue)
        switch level {
        case .debug:
            logger.debug("\(message, privacy: .public)")
        case .info:
            logger.info("\(message, privacy: .public)")
        case .warning:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        }
        if !isRunningTests {
            defaultSink.append(level: level, category: category, message: message)
        }
    }
}

final class RollingLogFileSink: Sendable {
    let fileURL: URL
    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "com.relevatist.wisp.log-file", qos: .utility)

    init(fileURL: URL, maxBytes: UInt64) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
    }

    func append(level: WispLogLevel, category: WispLogCategory, message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let singleLine = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let line = "\(timestamp) [\(level.rawValue)] [\(category.rawValue)] \(singleLine)\n"
        guard let data = line.data(using: .utf8) else { return }

        queue.async { [fileURL, maxBytes] in
            Self.writeSync(data: data, to: fileURL, maxBytes: maxBytes)
        }
    }

    func flush() {
        queue.sync {}
    }

    private static func writeSync(data: Data, to fileURL: URL, maxBytes: UInt64) {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? UInt64,
           size + UInt64(data.count) > maxBytes {
            let rotatedURL = fileURL.appendingPathExtension("1")
            try? fm.removeItem(at: rotatedURL)
            try? fm.moveItem(at: fileURL, to: rotatedURL)
        }

        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: data)
            return
        }

        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Logging must never crash or surface modal errors.
        }
    }
}
