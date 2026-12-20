import Foundation
import NIOCore
import NIOEmbedded
import Testing
@testable import WispCore

private final class SMTPLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Deterministic in-process SMTP wire responder installed below `SMTPLineStreamHandler`.
private final class ScriptedSMTPServerHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var outboundBuffer = ByteBuffer()
    private var inDataMode = false
    private var currentDataPayload = ""
    private let recordedCommands: SMTPLockedBox<[String]>
    private let recordedData: SMTPLockedBox<String>
    private let onCommand: @Sendable (String) -> [String]
    private let onDataEnd: @Sendable (String) -> [String]

    init(
        recordedCommands: SMTPLockedBox<[String]>,
        recordedData: SMTPLockedBox<String>,
        onCommand: @escaping @Sendable (String) -> [String],
        onDataEnd: @escaping @Sendable (String) -> [String] = { _ in ["250 2.0.0 OK queued"] }
    ) {
        self.recordedCommands = recordedCommands
        self.recordedData = recordedData
        self.onCommand = onCommand
        self.onDataEnd = onDataEnd
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        var chunk = unwrapOutboundIn(data)
        outboundBuffer.writeBuffer(&chunk)
        promise?.succeed(())
        processLines(context: context)
    }

    private func processLines(context: ChannelHandlerContext) {
        while let newlineIdx = outboundBuffer.readableBytesView.firstIndex(of: 0x0A) {
            let length = newlineIdx - outboundBuffer.readerIndex + 1
            guard var lineBytes = outboundBuffer.readBytes(length: length) else { break }
            if lineBytes.last == 0x0A { lineBytes.removeLast() }
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            let line = String(decoding: lineBytes, as: UTF8.self)

            if inDataMode {
                if line == "." {
                    inDataMode = false
                    let finished = currentDataPayload
                    currentDataPayload = ""
                    recordedData.withLock { $0 = finished }
                    emitLines(onDataEnd(finished), context: context)
                } else {
                    currentDataPayload += line + "\r\n"
                }
                continue
            }

            recordedCommands.withLock { $0.append(line) }
            let replies = onCommand(line)
            if line.uppercased() == "DATA", replies.last?.hasPrefix("354") == true {
                inDataMode = true
                currentDataPayload = ""
            }
            emitLines(replies, context: context)
        }
    }

    private func emitLines(_ lines: [String], context: ChannelHandlerContext) {
        guard !lines.isEmpty else { return }
        let payload = lines.joined(separator: "\r\n") + "\r\n"
        var buf = context.channel.allocator.buffer(capacity: payload.utf8.count)
        buf.writeString(payload)
        context.fireChannelRead(wrapInboundOut(buf))
    }
}

private func makeScriptedSMTPClient(
    config: SMTPAccountConfig = SMTPAccountConfig(
        host: "smtp.example.com",
        port: 465,
        security: .tls,
        username: "alice@example.com",
        password: "secret"
    ),
    greeting: String = "220 smtp.example.com ESMTP ready",
    tlsUpgraded: SMTPLockedBox<Bool> = SMTPLockedBox(false),
    recordedCommands: SMTPLockedBox<[String]> = SMTPLockedBox([]),
    recordedData: SMTPLockedBox<String> = SMTPLockedBox(""),
    onCommand: @escaping @Sendable (String) -> [String],
    onDataEnd: @escaping @Sendable (String) -> [String] = { _ in ["250 2.0.0 OK queued"] }
) -> NativeSMTPClient {
    let factory: SMTPTransportFactory = { _ in
        let channel = NIOAsyncTestingChannel()
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let lineHandler = SMTPLineStreamHandler(continuation: continuation)

        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.addHandler(
                ScriptedSMTPServerHandler(
                    recordedCommands: recordedCommands,
                    recordedData: recordedData,
                    onCommand: onCommand,
                    onDataEnd: onDataEnd
                )
            )
            try channel.pipeline.syncOperations.addHandler(lineHandler)
        }.get()

        var greetingBuf = channel.allocator.buffer(capacity: greeting.utf8.count + 2)
        greetingBuf.writeString(greeting + "\r\n")
        try await channel.writeInbound(greetingBuf)

        let upgrader: @Sendable (any Channel, String, Int) async throws -> Void = { channel, _, consumedLines in
            try await channel.eventLoop.submit {
                try lineHandler.validateNoBufferedPlaintext(consumedLines: consumedLines)
                tlsUpgraded.withLock { $0 = true }
            }.get()
        }

        return SMTPTransportConnection(
            channel: channel,
            lines: stream,
            upgradeTLS: upgrader
        )
    }

    return NativeSMTPClient(config: config, transportFactory: factory)
}

@Suite("NativeSMTPClient Protocol")
struct SMTPClientTests {
    @Test("Sends message with EHLO, AUTH PLAIN, To/Cc/Bcc envelope, dot-stuffed DATA, and QUIT")
    func sendsWithAuthPlainBccAndDotStuffing() async throws {
        let commands = SMTPLockedBox<[String]>([])
        let dataPayload = SMTPLockedBox<String>("")

        let client = makeScriptedSMTPClient(
            recordedCommands: commands,
            recordedData: dataPayload
        ) { line in
            let upper = line.uppercased()
            if upper.hasPrefix("EHLO ") {
                return [
                    "250-smtp.example.com",
                    "250-SIZE 35882577",
                    "250 AUTH PLAIN LOGIN",
                ]
            } else if upper.hasPrefix("AUTH PLAIN ") {
                return ["235 2.7.0 Authentication successful"]
            } else if upper.hasPrefix("MAIL FROM:") || upper.hasPrefix("RCPT TO:") {
                return ["250 2.1.0 OK"]
            } else if upper == "DATA" {
                return ["354 Go ahead"]
            } else if upper == "QUIT" {
                return ["221 2.0.0 Bye"]
            }
            return ["500 Unrecognized command: \(line)"]
        }

        let message = OutgoingMIMEMessage(
            from: EmailAddress(displayName: "Alice", address: "alice@example.com"),
            to: [EmailAddress(address: "bob@example.com")],
            cc: [EmailAddress(address: "carol@example.com")],
            bcc: [EmailAddress(address: "secret@example.com")],
            subject: "Dot test",
            plainBody: "Hello\n.leading dot\n..double dot\nEnd"
        )

        try await client.send(message)

        let expectedB64 = Data("\0alice@example.com\0secret".utf8).base64EncodedString()
        let recorded = commands.withLock { $0 }
        #expect(recorded == [
            "EHLO wisp.local",
            "AUTH PLAIN \(expectedB64)",
            "MAIL FROM:<alice@example.com>",
            "RCPT TO:<bob@example.com>",
            "RCPT TO:<carol@example.com>",
            "RCPT TO:<secret@example.com>",
            "DATA",
            "QUIT",
        ])

        let wireData = dataPayload.withLock { $0 }
        // Bcc must never appear in DATA headers
        #expect(!wireData.contains("secret@example.com"))
        // Leading dots must be dot-stuffed per RFC 5321
        #expect(wireData.contains("..leading dot\r\n"))
        #expect(wireData.contains("...double dot\r\n"))
    }

    @Test("Negotiates STARTTLS and authenticates with AUTH LOGIN")
    func starttlsAndAuthLogin() async throws {
        let commands = SMTPLockedBox<[String]>([])
        let tlsUpgraded = SMTPLockedBox(false)
        let config = SMTPAccountConfig(
            host: "smtp.example.com",
            port: 587,
            security: .starttls,
            username: "alice@example.com",
            password: "secret"
        )

        let client = makeScriptedSMTPClient(
            config: config,
            tlsUpgraded: tlsUpgraded,
            recordedCommands: commands
        ) { line in
            let upper = line.uppercased()
            if upper.hasPrefix("EHLO ") {
                if tlsUpgraded.withLock({ $0 }) {
                    return [
                        "250-smtp.example.com",
                        "250 AUTH LOGIN",
                    ]
                } else {
                    return [
                        "250-smtp.example.com",
                        "250 STARTTLS",
                    ]
                }
            } else if upper == "STARTTLS" {
                return ["220 2.0.0 Ready to start TLS"]
            } else if upper == "AUTH LOGIN" {
                return ["334 VXNlcm5hbWU6"]
            } else if line == Data("alice@example.com".utf8).base64EncodedString() {
                return ["334 UGFzc3dvcmQ6"]
            } else if line == Data("secret".utf8).base64EncodedString() {
                return ["235 2.7.0 Authentication successful"]
            } else if upper == "QUIT" {
                return ["221 Bye"]
            }
            return ["500 Unexpected: \(line)"]
        }

        try await client.verifyConnection()
        #expect(tlsUpgraded.withLock { $0 } == true)

        let recorded = commands.withLock { $0 }
        #expect(recorded == [
            "EHLO wisp.local",
            "STARTTLS",
            "EHLO wisp.local",
            "AUTH LOGIN",
            Data("alice@example.com".utf8).base64EncodedString(),
            Data("secret".utf8).base64EncodedString(),
            "QUIT",
        ])
    }

    @Test("Reports server errors and rejects messages with no recipients")
    func errorHandling() async throws {
        let authFailClient = makeScriptedSMTPClient { line in
            let upper = line.uppercased()
            if upper.hasPrefix("EHLO ") {
                return ["250-smtp.example.com", "250 AUTH PLAIN"]
            } else if upper.hasPrefix("AUTH PLAIN ") {
                return ["535 5.7.8 Authentication credentials invalid"]
            }
            return ["500 Unexpected"]
        }

        await #expect(throws: SMTPError.authenticationFailed("535 5.7.8 Authentication credentials invalid")) {
            try await authFailClient.verifyConnection()
        }

        let rcptFailClient = makeScriptedSMTPClient { line in
            let upper = line.uppercased()
            if upper.hasPrefix("EHLO ") {
                return ["250-smtp.example.com", "250 AUTH PLAIN"]
            } else if upper.hasPrefix("AUTH PLAIN ") {
                return ["235 OK"]
            } else if upper.hasPrefix("MAIL FROM:") {
                return ["250 OK"]
            } else if upper.hasPrefix("RCPT TO:") {
                return ["550 5.1.1 User unknown"]
            }
            return ["250 OK"]
        }

        let noRecipientMsg = OutgoingMIMEMessage(
            from: EmailAddress(address: "alice@example.com"),
            to: [],
            subject: "Empty",
            plainBody: "Body"
        )
        await #expect(throws: SMTPError.noRecipients) {
            try await rcptFailClient.send(noRecipientMsg)
        }

        let badRecipientMsg = OutgoingMIMEMessage(
            from: EmailAddress(address: "alice@example.com"),
            to: [EmailAddress(address: "nobody@example.com")],
            subject: "Hello",
            plainBody: "Body"
        )
        await #expect(throws: SMTPError.commandFailed(command: "RCPT TO", code: 550, message: "5.1.1 User unknown")) {
            try await rcptFailClient.send(badRecipientMsg)
        }
    }

    @Test("Rejects STARTTLS if server injects extra plaintext bytes after 220 (CVE-2011-0411)")
    func rejectsStartTLSPlaintextInjection() async throws {
        let tlsUpgraded = SMTPLockedBox(false)
        let config = SMTPAccountConfig(
            host: "smtp.example.com",
            port: 587,
            security: .starttls,
            username: "alice@example.com",
            password: "secret"
        )

        let client = makeScriptedSMTPClient(
            config: config,
            tlsUpgraded: tlsUpgraded
        ) { line in
            let upper = line.uppercased()
            if upper.hasPrefix("EHLO ") {
                return ["250-smtp.example.com", "250 STARTTLS"]
            } else if upper == "STARTTLS" {
                // Simulate a MITM injecting a second plaintext response in the same packet as 220
                return ["220 2.0.0 Ready to start TLS", "250 Injected plaintext response"]
            }
            return ["500 Unexpected"]
        }

        await #expect(throws: SMTPError.tlsUpgradeFailed("Unexpected buffered plaintext data before STARTTLS")) {
            try await client.verifyConnection()
        }
        #expect(tlsUpgraded.withLock { $0 } == false)
    }
}
