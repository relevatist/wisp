import Foundation
import NIOCore
import NIOEmbedded
import NIOIMAP
import NIOIMAPCore
import Testing
@testable import WispCore

private final class LockedBox<T>: @unchecked Sendable {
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

/// Deterministic in-process IMAP wire responder installed below `IMAPClientHandler`.
private final class ScriptedIMAPServerHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var outboundBuffer = ByteBuffer()
    private var pendingLiteralBytes: Int = 0
    private var awaitingAppendFinishCRLF: Bool = false
    private var pendingAppendTag: String?
    private let commands: LockedBox<[String]>
    private let responder: @Sendable (String, String) -> [String]

    init(
        commands: LockedBox<[String]>,
        responder: @escaping @Sendable (String, String) -> [String]
    ) {
        self.commands = commands
        self.responder = responder
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        var chunk = unwrapOutboundIn(data)
        outboundBuffer.writeBuffer(&chunk)
        promise?.succeed(())
        processBufferedClientData(context: context)
    }

    private func processBufferedClientData(context: ChannelHandlerContext) {
        while true {
            if pendingLiteralBytes > 0 {
                guard outboundBuffer.readableBytes >= pendingLiteralBytes else { return }
                let literalBytes = outboundBuffer.readBytes(length: pendingLiteralBytes) ?? []
                pendingLiteralBytes = 0
                let literalText = String(decoding: literalBytes, as: UTF8.self)
                commands.withLock { $0.append("<LITERAL:\(literalBytes.count):\(literalText)>") }
                awaitingAppendFinishCRLF = true
                continue
            }

            if awaitingAppendFinishCRLF {
                guard let newlineIdx = outboundBuffer.readableBytesView.firstIndex(of: 0x0A) else {
                    return
                }
                let length = newlineIdx - outboundBuffer.readerIndex + 1
                _ = outboundBuffer.readBytes(length: length)
                awaitingAppendFinishCRLF = false
                if let tag = pendingAppendTag {
                    pendingAppendTag = nil
                    emitLines(["\(tag) OK APPEND completed"], context: context)
                }
                continue
            }

            guard let newlineIdx = outboundBuffer.readableBytesView.firstIndex(of: 0x0A) else {
                return
            }
            let length = newlineIdx - outboundBuffer.readerIndex + 1
            guard var lineBytes = outboundBuffer.readBytes(length: length) else { return }
            if lineBytes.last == 0x0A { lineBytes.removeLast() }
            if lineBytes.last == 0x0D { lineBytes.removeLast() }

            let line = String(decoding: lineBytes, as: UTF8.self)
            commands.withLock { $0.append(line) }

            // Handle synchronizing literal `{N}` at end of line (e.g. APPEND)
            if line.hasSuffix("}"),
               let openBrace = line.lastIndex(of: "{"),
               let count = Int(line[line.index(after: openBrace)..<line.index(before: line.endIndex)]) {
                pendingLiteralBytes = count
                pendingAppendTag = line.split(separator: " ").first.map(String.init)
                emitLines(["+ Ready for literal data"], context: context)
                continue
            }

            // Handle non-synchronizing literal `{N+}`
            if line.hasSuffix("+}"),
               let openBrace = line.lastIndex(of: "{"),
               let count = Int(line[line.index(after: openBrace)..<line.index(line.endIndex, offsetBy: -2)]) {
                pendingLiteralBytes = count
                pendingAppendTag = line.split(separator: " ").first.map(String.init)
                continue
            }

            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            let tag = parts.first.map(String.init) ?? ""
            let rest = parts.count > 1 ? String(parts[1]) : ""

            let replyLines = responder(tag, rest)
            emitLines(replyLines, context: context)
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

private func makeScriptedIMAPClient(
    config: IMAPAccountConfig = IMAPAccountConfig(
        host: "imap.example.com",
        port: 993,
        security: .tls,
        username: "alice@example.com",
        password: "secret"
    ),
    greeting: String,
    tlsUpgraded: LockedBox<Bool> = LockedBox(false),
    commands: LockedBox<[String]> = LockedBox([]),
    responder: @escaping @Sendable (String, String) -> [String]
) -> NIOIMAPClient {
    let factory: IMAPTransportFactory = { _ in
        let channel = NIOAsyncTestingChannel()
        let (stream, continuation) = AsyncThrowingStream<Response, Error>.makeStream()
        let responseHandler = IMAPResponseStreamHandler(continuation: continuation)

        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.addHandler(
                ScriptedIMAPServerHandler(commands: commands, responder: responder)
            )
            try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
            try channel.pipeline.syncOperations.addHandler(responseHandler)
        }.get()

        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 993))

        // Deliver initial greeting through IMAPClientHandler
        var greetingBuf = channel.allocator.buffer(capacity: greeting.utf8.count + 2)
        greetingBuf.writeString(greeting + "\r\n")
        try await channel.writeInbound(greetingBuf)

        let upgrader: @Sendable (any Channel, String, Int) async throws -> Void = { channel, _, consumed in
            try await channel.eventLoop.submit {
                try responseHandler.validateNoBufferedResponses(consumedResponses: consumed)
                tlsUpgraded.withLock { $0 = true }
            }.get()
        }

        return IMAPTransportConnection(
            channel: channel,
            responses: stream,
            upgradeTLS: upgrader
        )
    }

    return NIOIMAPClient(config: config, transportFactory: factory)
}

@Suite("NIOIMAPClient Protocol")
struct IMAPClientTests {
    @Test("Authenticates with LOGIN, lists mailboxes with SPECIAL-USE, and checks STATUS")
    func loginListAndStatus() async throws {
        let commands = LockedBox<[String]>([])
        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 SPECIAL-USE] Ready",
            commands: commands
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper.hasPrefix("LOGIN ") {
                return ["\(tag) OK LOGIN completed"]
            } else if upper.hasPrefix("LIST ") {
                return [
                    #"* LIST (\HasNoChildren) "/" "INBOX""#,
                    #"* LIST (\HasNoChildren \Sent) "/" "Sent Mail""#,
                    #"* LIST (\HasNoChildren \Trash) "/" "Deleted""#,
                    #"* LIST (\HasNoChildren \Archive) "/" "All Mail""#,
                    #"* LIST (\HasNoChildren) "/" "Work/Projects""#,
                    "\(tag) OK LIST completed",
                ]
            } else if upper.hasPrefix("STATUS ") {
                return [
                    #"* STATUS "INBOX" (MESSAGES 42 UNSEEN 5 UIDNEXT 101 UIDVALIDITY 987654)"#,
                    "\(tag) OK STATUS completed",
                ]
            } else if upper == "LOGOUT" {
                return ["* BYE Logging out", "\(tag) OK LOGOUT completed"]
            }
            return ["\(tag) BAD Unexpected command: \(rest)"]
        }

        let mailboxes = try await client.listMailboxes()
        #expect(mailboxes.count == 5)
        #expect(mailboxes[0].imapName == "INBOX")
        #expect(mailboxes[0].role == .inbox)
        #expect(mailboxes[1].imapName == "Sent Mail")
        #expect(mailboxes[1].role == .sent)
        #expect(mailboxes[2].role == .trash)
        #expect(mailboxes[3].role == .archive)
        #expect(mailboxes[4].role == .custom)

        let status = try await client.mailboxStatus(mailbox: "INBOX")
        #expect(status == MailboxStatus(uidValidity: 987_654, uidNext: 101, messageCount: 42, unseenCount: 5))

        await client.disconnect()
        let recorded = commands.withLock { $0 }
        #expect(recorded.contains { $0.contains("LOGIN") })
        #expect(recorded.contains { $0.contains("LIST") })
        #expect(recorded.contains { $0.contains("STATUS") })
    }

    @Test("Negotiates STARTTLS, discards pre-TLS capabilities, and uses AUTHENTICATE PLAIN")
    func starttlsAndAuthenticatePlain() async throws {
        let commands = LockedBox<[String]>([])
        let tlsUpgraded = LockedBox(false)
        let config = IMAPAccountConfig(
            host: "imap.example.com",
            port: 143,
            security: .starttls,
            username: "alice@example.com",
            password: "secret"
        )

        let client = makeScriptedIMAPClient(
            config: config,
            greeting: "* OK [CAPABILITY IMAP4rev1 STARTTLS LOGINDISABLED] Ready",
            tlsUpgraded: tlsUpgraded,
            commands: commands
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper == "STARTTLS" {
                return ["\(tag) OK Begin TLS negotiation"]
            } else if upper == "CAPABILITY" {
                return [
                    "* CAPABILITY IMAP4rev1 AUTH=PLAIN MOVE",
                    "\(tag) OK CAPABILITY completed",
                ]
            } else if upper.hasPrefix("AUTHENTICATE PLAIN") {
                return ["+ "]
            } else if tag == Data("\0alice@example.com\0secret".utf8).base64EncodedString() {
                return ["A0003 OK AUTHENTICATE completed"]
            } else if upper == "LOGOUT" {
                return ["* BYE Bye", "\(tag) OK LOGOUT completed"]
            }
            return ["\(tag) BAD Unexpected: \(tag) \(rest)"]
        }

        try await client.verifyConnection()
        #expect(tlsUpgraded.withLock { $0 } == true)
        await client.disconnect()

        let recorded = commands.withLock { $0 }
        #expect(recorded.contains { $0.hasSuffix("STARTTLS") })
        #expect(recorded.contains { $0.hasSuffix("CAPABILITY") })
        #expect(recorded.contains { $0.contains("AUTHENTICATE PLAIN") })
    }

    @Test("Fetches envelopes with UIDVALIDITY, flags, decoded subject, and attachment detection")
    func fetchEnvelopes() async throws {
        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready"
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper.hasPrefix("LOGIN ") {
                return ["\(tag) OK LOGIN completed"]
            } else if upper.hasPrefix("EXAMINE ") {
                return [
                    "* 1 EXISTS",
                    "* OK [UIDVALIDITY 555111] UIDs valid",
                    "\(tag) OK [READ-ONLY] EXAMINE completed",
                ]
            } else if upper.hasPrefix("UID FETCH ") {
                let envelopeLine = #"* 1 FETCH (UID 42 FLAGS (\Seen \Flagged) INTERNALDATE "19-Dec-2026 12:00:00 +0000" ENVELOPE ("Sat, 19 Dec 2026 12:00:00 +0000 (UTC)" "=?UTF-8?B?Q2Fmw6k=?=" (("Alice" NIL "alice" "example.com")) (("Alice" NIL "alice" "example.com")) (("Alice" NIL "alice" "example.com")) (("Bob" NIL "bob" "example.com")) (("Carol" NIL "carol" "example.com")) NIL NIL "<msg42@example.com>") BODYSTRUCTURE (("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 12 1 NIL NIL NIL NIL)("APPLICATION" "PDF" ("NAME" "doc.pdf") NIL NIL "BASE64" 512 NIL ("ATTACHMENT" ("FILENAME" "doc.pdf")) NIL NIL) "MIXED" ("BOUNDARY" "b") NIL NIL NIL))"#
                return [envelopeLine, "\(tag) OK UID FETCH completed"]
            }
            return ["\(tag) OK"]
        }

        let (uidValidity, envelopes) = try await client.fetchEnvelopes(mailbox: "INBOX", uidRange: 1...50)
        #expect(uidValidity == 555_111)
        #expect(envelopes.count == 1)
        #expect(envelopes[0].uid == 42)
        #expect(envelopes[0].subject == "Caf\u{00E9}")
        #expect(envelopes[0].from == "Alice <alice@example.com>")
        #expect(envelopes[0].to == "Bob <bob@example.com>")
        #expect(envelopes[0].cc == "Carol <carol@example.com>")
        #expect(envelopes[0].messageIdHeader == "<msg42@example.com>")
        #expect(envelopes[0].flags == [.seen, .flagged])
        #expect(envelopes[0].hasAttachments == true)
    }

    @Test("Fetches full message body and individual attachment part")
    func fetchBodyAndAttachment() async throws {
        let rawMIME = """
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="m"\r
        \r
        --m\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Hello body\r
        --m\r
        Content-Type: application/pdf; name="file.pdf"\r
        Content-Disposition: attachment; filename="file.pdf"\r
        Content-Transfer-Encoding: base64\r
        \r
        JVBERi0xLjc=\r
        --m--\r
        """

        let partMimeHeader = "Content-Type: application/pdf; name=\"file.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\n"
        let partBodyBase64 = "JVBERi0xLjc="

        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready"
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper.hasPrefix("LOGIN ") {
                return ["\(tag) OK LOGIN completed"]
            } else if upper.hasPrefix("EXAMINE ") {
                return ["* OK [UIDVALIDITY 100] OK", "\(tag) OK EXAMINE completed"]
            } else if upper.contains("BODY.PEEK[2.MIME]") {
                return [
                    "* 1 FETCH (UID 7 BODY[2.MIME] {\(partMimeHeader.utf8.count)}\r\n\(partMimeHeader) BODY[2] {\(partBodyBase64.utf8.count)}\r\n\(partBodyBase64))",
                    "\(tag) OK UID FETCH completed",
                ]
            } else if upper.contains("BODY.PEEK[]") {
                return [
                    "* 1 FETCH (UID 7 BODY[] {\(rawMIME.utf8.count)}\r\n\(rawMIME))",
                    "\(tag) OK UID FETCH completed",
                ]
            }
            return ["\(tag) OK"]
        }

        let body = try await client.fetchBody(mailbox: "INBOX", uid: 7)
        #expect(body.plain == "Hello body")
        #expect(body.attachments.count == 1)
        #expect(body.attachments[0].partId == "2")

        let attachmentData = try await client.fetchAttachment(mailbox: "INBOX", uid: 7, partId: "2")
        #expect(attachmentData == Data("%PDF-1.7".utf8))
    }

    @Test("Supports STORE flags, MOVE with MOVE capability, MOVE fallback, DELETE, and APPEND")
    func storeMoveDeleteAndAppend() async throws {
        // 1. Server WITH MOVE capability
        let moveCommands = LockedBox<[String]>([])
        let moveClient = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 MOVE] Ready",
            commands: moveCommands
        ) { tag, _ in
            ["\(tag) OK done"]
        }

        try await moveClient.storeFlags(mailbox: "INBOX", uids: [10, 11], add: [.seen, .flagged], remove: [.draft])
        try await moveClient.move(mailbox: "INBOX", uids: [10], to: "Archive")
        try await moveClient.delete(mailbox: "INBOX", uids: [11])
        try await moveClient.append(mailbox: "Sent", rawMessage: Data("Subject: Hi\r\n\r\nBody".utf8), flags: [.seen])

        let recordedMove = moveCommands.withLock { $0 }
        #expect(recordedMove.contains { $0.contains("UID STORE 10:11 +FLAGS.SILENT (\\Seen \\Flagged)") })
        #expect(recordedMove.contains { $0.contains("UID STORE 10:11 -FLAGS.SILENT (\\Draft)") })
        #expect(recordedMove.contains { $0.contains("UID MOVE 10 \"Archive\"") || $0.contains("UID MOVE 10 Archive") })
        #expect(recordedMove.contains { $0.contains("UID STORE 11 +FLAGS.SILENT (\\Deleted)") })
        #expect(recordedMove.contains { $0.hasSuffix("EXPUNGE") })
        #expect(recordedMove.contains { $0.contains("APPEND") && $0.contains("\\Seen") })
        #expect(recordedMove.contains { $0.contains("<LITERAL:19:Subject: Hi\r\n\r\nBody>") })

        // 2. Server WITHOUT MOVE capability (falls back to UID COPY + UID STORE \Deleted + EXPUNGE)
        let fallbackCommands = LockedBox<[String]>([])
        let fallbackClient = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready",
            commands: fallbackCommands
        ) { tag, _ in
            ["\(tag) OK done"]
        }

        try await fallbackClient.move(mailbox: "INBOX", uids: [20], to: "Archive")
        let recordedFallback = fallbackCommands.withLock { $0 }
        #expect(recordedFallback.contains { $0.contains("UID COPY 20") })
        #expect(recordedFallback.contains { $0.contains("UID STORE 20 +FLAGS.SILENT (\\Deleted)") })
        #expect(recordedFallback.contains { $0.hasSuffix("EXPUNGE") })
        #expect(!recordedFallback.contains { $0.contains("UID MOVE") })
    }

    @Test("Parses RFC 4315 COPYUID mappings on UID MOVE and UID COPY fallback")
    func moveWithUIDMappingParsesCopyUID() async throws {
        // 1. UID MOVE with untagged OK [COPYUID ...]
        let untaggedClient = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 MOVE UIDPLUS] Ready"
        ) { tag, rest in
            if rest.uppercased().contains("UID MOVE ") {
                return [
                    "* OK [COPYUID 99 10,12:13 500,502:503] Moved",
                    "\(tag) OK UID MOVE completed",
                ]
            }
            return ["\(tag) OK done"]
        }
        let untaggedMap = try await untaggedClient.moveWithUIDMapping(
            mailbox: "INBOX",
            uids: [10, 12, 13],
            to: "Archive"
        )
        #expect(untaggedMap == [10: 500, 12: 502, 13: 503])

        // 2. UID COPY fallback with tagged OK [COPYUID ...]
        let fallbackClient = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 UIDPLUS] Ready"
        ) { tag, rest in
            if rest.uppercased().contains("UID COPY ") {
                return ["\(tag) OK [COPYUID 42 20 888] COPY completed"]
            }
            return ["\(tag) OK done"]
        }
        let fallbackMap = try await fallbackClient.moveWithUIDMapping(
            mailbox: "INBOX",
            uids: [20],
            to: "Archive"
        )
        #expect(fallbackMap == [20: 888])

        // 3. Server omitting COPYUID returns empty mapping
        let plainClient = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 MOVE] Ready"
        ) { tag, _ in
            ["\(tag) OK done"]
        }
        let emptyMap = try await plainClient.moveWithUIDMapping(
            mailbox: "INBOX",
            uids: [30],
            to: "Archive"
        )
        #expect(emptyMap.isEmpty)
    }

    @Test("Throws IMAPError.authenticationFailed on LOGIN NO response")
    func loginFailureThrowsAuthenticationError() async throws {
        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready"
        ) { tag, rest in
            if rest.uppercased().hasPrefix("LOGIN ") {
                return ["\(tag) NO Invalid credentials"]
            }
            return ["\(tag) OK"]
        }

        await #expect(throws: IMAPError.authenticationFailed("Invalid credentials")) {
            try await client.verifyConnection()
        }
    }

    @Test("Handles uidRange 0...0, zero UIDs in mutations, and invalid attachment partIds safely")
    func guardsZeroUIDsAndInvalidPartIds() async throws {
        let commands = LockedBox<[String]>([])
        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready",
            commands: commands
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper.hasPrefix("EXAMINE ") {
                return ["* OK [UIDVALIDITY 777] OK", "\(tag) OK EXAMINE completed"]
            }
            return ["\(tag) OK done"]
        }

        let (uidValidity, envelopes) = try await client.fetchEnvelopes(mailbox: "INBOX", uidRange: 0...0)
        #expect(uidValidity == 777)
        #expect(envelopes.isEmpty)

        // Zero UIDs should be ignored without issuing UID STORE / UID MOVE / DELETE commands.
        try await client.storeFlags(mailbox: "INBOX", uids: [0], add: [.seen], remove: [])
        try await client.move(mailbox: "INBOX", uids: [0], to: "Archive")
        try await client.delete(mailbox: "INBOX", uids: [0])

        let recorded = commands.withLock { $0 }
        #expect(!recorded.contains { $0.contains("UID FETCH") })
        #expect(!recorded.contains { $0.contains("UID STORE") })
        #expect(!recorded.contains { $0.contains("UID COPY") })

        await #expect(throws: IMAPError.attachmentNotFound(uid: 7, partId: "1.abc")) {
            _ = try await client.fetchAttachment(mailbox: "INBOX", uid: 7, partId: "1.abc")
        }
        await #expect(throws: IMAPError.attachmentNotFound(uid: 7, partId: "0")) {
            _ = try await client.fetchAttachment(mailbox: "INBOX", uid: 7, partId: "0")
        }
        await #expect(throws: IMAPError.attachmentNotFound(uid: 7, partId: "")) {
            _ = try await client.fetchAttachment(mailbox: "INBOX", uid: 7, partId: "")
        }
    }

    @Test("Uses UID EXPUNGE when UIDPLUS capability is advertised")
    func usesUIDExpungeWithUIDPlus() async throws {
        let commands = LockedBox<[String]>([])
        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1 UIDPLUS] Ready",
            commands: commands
        ) { tag, _ in
            ["\(tag) OK done"]
        }

        try await client.delete(mailbox: "INBOX", uids: [15, 16])
        try await client.move(mailbox: "INBOX", uids: [21], to: "Archive")

        let recorded = commands.withLock { $0 }
        #expect(recorded.contains { $0.contains("UID EXPUNGE 15:16") })
        #expect(recorded.contains { $0.contains("UID EXPUNGE 21") })
        #expect(!recorded.contains { $0.hasSuffix(" EXPUNGE") })
    }

    @Test("Resets session state on fatal BYE and reconnects on next command")
    func resetsSessionOnFatalBye() async throws {
        let connectCount = LockedBox(0)
        let factory: IMAPTransportFactory = { _ in
            let attempt = connectCount.withLock { count -> Int in
                count += 1
                return count
            }
            let channel = NIOAsyncTestingChannel()
            let (stream, continuation) = AsyncThrowingStream<Response, Error>.makeStream()
            let cmds = LockedBox<[String]>([])

            try await channel.eventLoop.submit {
                try channel.pipeline.syncOperations.addHandler(
                    ScriptedIMAPServerHandler(commands: cmds) { tag, rest in
                        let upper = rest.uppercased()
                        if upper.hasPrefix("LOGIN ") {
                            return ["\(tag) OK LOGIN completed"]
                        }
                        if attempt == 1 && upper.hasPrefix("STATUS ") {
                            return ["* BYE Server restarting"]
                        }
                        if upper.hasPrefix("STATUS ") {
                            return [
                                #"* STATUS "INBOX" (MESSAGES 3 UNSEEN 1 UIDNEXT 10 UIDVALIDITY 42)"#,
                                "\(tag) OK STATUS completed",
                            ]
                        }
                        return ["\(tag) OK"]
                    }
                )
                try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
                try channel.pipeline.syncOperations.addHandler(IMAPResponseStreamHandler(continuation: continuation))
            }.get()

            try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 993))
            var greetingBuf = channel.allocator.buffer(capacity: 64)
            greetingBuf.writeString("* OK [CAPABILITY IMAP4rev1] Ready\r\n")
            try await channel.writeInbound(greetingBuf)

            return IMAPTransportConnection(
                channel: channel,
                responses: stream,
                upgradeTLS: { _, _, _ in }
            )
        }

        let client = NIOIMAPClient(
            config: IMAPAccountConfig(host: "imap.example.com", username: "a", password: "p"),
            transportFactory: factory
        )

        await #expect(throws: IMAPError.commandFailed(command: "STATUS", status: "BYE", message: "Server restarting")) {
            _ = try await client.mailboxStatus(mailbox: "INBOX")
        }

        let status = try await client.mailboxStatus(mailbox: "INBOX")
        #expect(status.uidValidity == 42)
        #expect(connectCount.withLock { $0 } == 2)
    }

    @Test("Serializes concurrent IMAP calls without interleaving writes or connection setup")
    func serializesConcurrentCalls() async throws {
        let connectCount = LockedBox(0)
        let commands = LockedBox<[String]>([])
        let rawBody = "Content-Type: text/plain\r\n\r\nHello concurrent"

        let factory: IMAPTransportFactory = { _ in
            await Task.yield()
            connectCount.withLock { $0 += 1 }
            let channel = NIOAsyncTestingChannel()
            let (stream, continuation) = AsyncThrowingStream<Response, Error>.makeStream()

            try await channel.eventLoop.submit {
                try channel.pipeline.syncOperations.addHandler(
                    ScriptedIMAPServerHandler(commands: commands) { tag, rest in
                        let upper = rest.uppercased()
                        if upper.hasPrefix("LOGIN ") {
                            return ["\(tag) OK LOGIN completed"]
                        } else if upper.hasPrefix("EXAMINE ") || upper.hasPrefix("SELECT ") {
                            return ["* OK [UIDVALIDITY 321] OK", "\(tag) OK selected"]
                        } else if upper.contains("BODY.PEEK[]") {
                            return [
                                "* 1 FETCH (UID 5 BODY[] {\(rawBody.utf8.count)}\r\n\(rawBody))",
                                "\(tag) OK UID FETCH completed",
                            ]
                        } else if upper.hasPrefix("UID FETCH ") {
                            return ["\(tag) OK UID FETCH completed"]
                        } else if upper.hasPrefix("UID STORE ") {
                            return ["\(tag) OK UID STORE completed"]
                        }
                        return ["\(tag) OK"]
                    }
                )
                try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
                try channel.pipeline.syncOperations.addHandler(IMAPResponseStreamHandler(continuation: continuation))
            }.get()

            try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 993))
            var greetingBuf = channel.allocator.buffer(capacity: 64)
            greetingBuf.writeString("* OK [CAPABILITY IMAP4rev1] Ready\r\n")
            try await channel.writeInbound(greetingBuf)

            return IMAPTransportConnection(
                channel: channel,
                responses: stream,
                upgradeTLS: { _, _, _ in }
            )
        }

        let client = NIOIMAPClient(
            config: IMAPAccountConfig(host: "imap.example.com", username: "a", password: "p"),
            transportFactory: factory
        )

        async let envelopesTask = client.fetchEnvelopes(mailbox: "INBOX", uidRange: 1...10)
        async let bodyTask = client.fetchBody(mailbox: "INBOX", uid: 5)
        async let flagsTask: Void = client.storeFlags(mailbox: "INBOX", uids: [5], add: [.seen], remove: [])

        let (envResult, bodyResult, _) = try await (envelopesTask, bodyTask, flagsTask)
        #expect(envResult.uidValidity == 321)
        #expect(bodyResult.plain == "Hello concurrent")
        // Connection should only have been established once despite 3 concurrent calls.
        #expect(connectCount.withLock { $0 } == 1)
    }

    @Test("Re-selects mailbox when STATUS reports a new UIDVALIDITY on a reused client")
    func reselectsMailboxWhenStatusUIDValidityChanges() async throws {
        let currentUIDValidity = LockedBox<UInt32>(100)
        let examineCount = LockedBox(0)

        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready"
        ) { tag, rest in
            let upper = rest.uppercased()
            let validity = currentUIDValidity.withLock { $0 }
            if upper.hasPrefix("LOGIN ") {
                return ["\(tag) OK LOGIN completed"]
            } else if upper.hasPrefix("STATUS ") {
                return [
                    "* STATUS INBOX (UIDVALIDITY \(validity) UIDNEXT 2 MESSAGES 1 UNSEEN 0)",
                    "\(tag) OK STATUS completed",
                ]
            } else if upper.hasPrefix("EXAMINE ") {
                examineCount.withLock { $0 += 1 }
                return [
                    "* OK [UIDVALIDITY \(validity)] OK",
                    "\(tag) OK EXAMINE completed",
                ]
            } else if upper.hasPrefix("UID FETCH ") {
                return ["\(tag) OK UID FETCH completed"]
            }
            return ["\(tag) OK"]
        }

        let first = try await client.fetchEnvelopes(mailbox: "INBOX", uidRange: 1...1)
        #expect(first.uidValidity == 100)
        #expect(examineCount.withLock { $0 } == 1)

        // Server rotates UIDVALIDITY; STATUS on the reused client must invalidate cached selection.
        currentUIDValidity.withLock { $0 = 200 }
        let status = try await client.mailboxStatus(mailbox: "INBOX")
        #expect(status.uidValidity == 200)

        let second = try await client.fetchEnvelopes(mailbox: "INBOX", uidRange: 1...1)
        #expect(second.uidValidity == 200)
        #expect(examineCount.withLock { $0 } == 2)
    }

    @Test("Fetches envelopes from raw RFC 5322 HEADER.FIELDS without relying on server ENVELOPE grammar")
    func fetchesEnvelopesFromHeaderFields() async throws {
        let rawHeaders = [
            "From: \"Elena\" <elena@example.com>",
            "To: team@example.com",
            "Cc: ops@example.com",
            "Subject: =?UTF-8?B?SGVsbG8gV2lzcA==?=",
            "Date: Mon, 29 May 2023 09:15:00 +0000 (UTC)",
            "Message-ID: <hdr-42@example.com>",
            "Content-Type: multipart/mixed; boundary=\"b1\"",
            "",
            "",
        ].joined(separator: "\r\n")

        let client = makeScriptedIMAPClient(
            greeting: "* OK [CAPABILITY IMAP4rev1] Ready"
        ) { tag, rest in
            let upper = rest.uppercased()
            if upper.hasPrefix("LOGIN ") {
                return ["\(tag) OK LOGIN completed"]
            } else if upper.hasPrefix("EXAMINE ") {
                return ["* OK [UIDVALIDITY 777] OK", "\(tag) OK EXAMINE completed"]
            } else if upper.hasPrefix("UID FETCH ") {
                return [
                    "* 1 FETCH (UID 42 FLAGS (\\Seen \\Flagged) INTERNALDATE \"29-May-2023 09:15:00 +0000\" BODY[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID CONTENT-TYPE)] {\(rawHeaders.utf8.count)}\r\n\(rawHeaders))",
                    "\(tag) OK UID FETCH completed",
                ]
            }
            return ["\(tag) OK"]
        }

        let result = try await client.fetchEnvelopes(mailbox: "INBOX", uidRange: 42...42)
        #expect(result.uidValidity == 777)
        #expect(result.envelopes.count == 1)
        let env = result.envelopes[0]
        #expect(env.uid == 42)
        #expect(env.from == "\"Elena\" <elena@example.com>")
        #expect(env.to == "team@example.com")
        #expect(env.cc == "ops@example.com")
        #expect(env.subject == "Hello Wisp")
        #expect(env.messageIdHeader == "<hdr-42@example.com>")
        #expect(env.flags.contains(.seen))
        #expect(env.flags.contains(.flagged))
        #expect(env.hasAttachments == true)
    }
}
