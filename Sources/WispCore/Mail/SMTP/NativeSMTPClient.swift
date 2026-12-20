import Foundation
import NIOCore

/// Line-framing inbound handler for SMTP server replies.
final class SMTPLineStreamHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let stateLock = NSLock()
    private var buffer = ByteBuffer()
    private var yieldedLineCount: Int = 0
    private var bufferedByteCount: Int = 0

    init(continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)

        var linesToYield: [String] = []
        while let newlineIndex = buffer.readableBytesView.firstIndex(of: 0x0A) {
            let length = newlineIndex - buffer.readerIndex + 1
            guard var lineBytes = buffer.readBytes(length: length) else { break }
            if lineBytes.last == 0x0A { lineBytes.removeLast() }
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            linesToYield.append(String(decoding: lineBytes, as: UTF8.self))
        }

        let remainingBytes = buffer.readableBytes
        stateLock.lock()
        yieldedLineCount += linesToYield.count
        bufferedByteCount = remainingBytes
        stateLock.unlock()

        for line in linesToYield {
            continuation.yield(line)
        }
    }

    func validateNoBufferedPlaintext(consumedLines: Int) throws {
        stateLock.lock()
        let extraLines = yieldedLineCount - consumedLines
        let extraBytes = bufferedByteCount
        stateLock.unlock()

        if extraLines > 0 || extraBytes > 0 {
            throw SMTPError.tlsUpgradeFailed("Unexpected buffered plaintext data before STARTTLS")
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        WispLog.error(.smtp, "Channel error: \(String(reflecting: error))")
        continuation.finish(throwing: error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        continuation.finish()
        context.fireChannelInactive()
    }
}

struct SMTPTransportConnection: Sendable {
    let channel: any Channel
    let lines: AsyncThrowingStream<String, Error>
    let upgradeTLS: @Sendable (any Channel, String, Int) async throws -> Void
}

typealias SMTPTransportFactory = @Sendable (SMTPAccountConfig) async throws -> SMTPTransportConnection

struct SMTPResponse: Sendable, Equatable {
    let code: Int
    let lines: [String]

    var message: String {
        lines.joined(separator: "\n")
    }
}

struct SMTPCapabilities: Sendable, Equatable {
    var supportsStartTLS: Bool = false
    var authMechanisms: Set<String> = []

    static func parse(from lines: [String]) -> SMTPCapabilities {
        var caps = SMTPCapabilities()
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = trimmed.uppercased()
            if upper == "STARTTLS" {
                caps.supportsStartTLS = true
            } else if upper.hasPrefix("AUTH ") || upper.hasPrefix("AUTH=") {
                let remainder = upper.dropFirst(5)
                for token in remainder.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    caps.authMechanisms.insert(String(token))
                }
            }
        }
        return caps
    }
}

public actor NativeSMTPClient: SMTPClient {
    private let config: SMTPAccountConfig
    private let transportFactory: SMTPTransportFactory

    public init(config: SMTPAccountConfig, readIdleTimeout: TimeAmount = .seconds(60)) {
        self.config = config
        self.transportFactory = Self.makeDefaultTransportFactory(readIdleTimeout: readIdleTimeout)
    }

    init(config: SMTPAccountConfig, transportFactory: @escaping SMTPTransportFactory) {
        self.config = config
        self.transportFactory = transportFactory
    }

    public func verifyConnection() async throws {
        try await withSession { session in
            try await session.quit()
        }
    }

    public func send(_ message: OutgoingMIMEMessage) async throws {
        let recipients = message.allEnvelopeRecipients
        guard !recipients.isEmpty else {
            throw SMTPError.noRecipients
        }

        let rawMessage = MIMEBuilder.build(message)
        let stuffedData = Self.dotStuff(rawMessage)

        try await withSession { session in
            let fromAddr = sanitizeEnvelopeAddress(message.from.address)
            let mailResp = try await session.sendCommand("MAIL FROM:<\(fromAddr)>")
            guard mailResp.code == 250 else {
                throw SMTPError.commandFailed(command: "MAIL FROM", code: mailResp.code, message: mailResp.message)
            }

            for recipient in recipients {
                let rcptAddr = sanitizeEnvelopeAddress(recipient.address)
                let rcptResp = try await session.sendCommand("RCPT TO:<\(rcptAddr)>")
                guard rcptResp.code == 250 || rcptResp.code == 251 else {
                    throw SMTPError.commandFailed(command: "RCPT TO", code: rcptResp.code, message: rcptResp.message)
                }
            }

            let dataResp = try await session.sendCommand("DATA")
            guard dataResp.code == 354 else {
                throw SMTPError.commandFailed(command: "DATA", code: dataResp.code, message: dataResp.message)
            }

            try await session.writeRaw(stuffedData)
            let endResp = try await session.readResponse()
            guard endResp.code == 250 else {
                throw SMTPError.commandFailed(command: "DATA", code: endResp.code, message: endResp.message)
            }

            try await session.quit()
        }
    }

    // MARK: - Session Management

    private func withSession<T>(_ body: (SMTPSession) async throws -> T) async throws -> T {
        let connection: SMTPTransportConnection
        do {
            connection = try await transportFactory(config)
        } catch let error as SMTPError {
            throw error
        } catch {
            throw SMTPError.connectionFailed(error.localizedDescription)
        }

        let session = SMTPSession(channel: connection.channel, lines: connection.lines)
        do {
            try await establish(session, upgradeTLS: connection.upgradeTLS)
            let result = try await body(session)
            try? await connection.channel.close().get()
            return result
        } catch {
            try? await connection.channel.close().get()
            throw error
        }
    }

    private func establish(
        _ session: SMTPSession,
        upgradeTLS: @Sendable (any Channel, String, Int) async throws -> Void
    ) async throws {
        var stage = "SMTP greeting (check host, port, and SMTPS vs STARTTLS)"
        do {
            let greeting = try await session.readResponse()
            guard greeting.code == 220 else {
                throw SMTPError.connectionFailed("Unexpected SMTP greeting (\(greeting.code)): \(greeting.message)")
            }

            let domain = sanitizeEnvelopeAddress(config.ehloDomain.isEmpty ? "wisp.local" : config.ehloDomain)
            stage = "SMTP EHLO"
            var ehlo = try await session.sendCommand("EHLO \(domain)")
            guard ehlo.code == 250 else {
                throw SMTPError.commandFailed(command: "EHLO", code: ehlo.code, message: ehlo.message)
            }
            var capabilities = SMTPCapabilities.parse(from: ehlo.lines)

            if config.security == .starttls {
                guard capabilities.supportsStartTLS else {
                    throw SMTPError.tlsUpgradeFailed("Server does not advertise STARTTLS")
                }
                stage = "SMTP STARTTLS"
                let starttlsResp = try await session.sendCommand("STARTTLS")
                guard starttlsResp.code == 220 else {
                    throw SMTPError.tlsUpgradeFailed("STARTTLS rejected (\(starttlsResp.code)): \(starttlsResp.message)")
                }
                // Atomically validate no buffered pre-TLS plaintext (CVE-2011-0411) and install TLS on the event loop.
                let consumed = await session.consumedLineCount
                do {
                    try await upgradeTLS(session.channel, config.host, consumed)
                } catch let error as SMTPError {
                    throw error
                } catch {
                    throw SMTPError.tlsUpgradeFailed(error.localizedDescription)
                }

                // RFC 3207 Section 4.2: re-issue EHLO after TLS negotiation.
                stage = "SMTP post-STARTTLS EHLO (TLS handshake)"
                ehlo = try await session.sendCommand("EHLO \(domain)")
                guard ehlo.code == 250 else {
                    throw SMTPError.commandFailed(command: "EHLO", code: ehlo.code, message: ehlo.message)
                }
                capabilities = SMTPCapabilities.parse(from: ehlo.lines)
            }

            stage = "SMTP authentication"
            try await authenticate(session, capabilities: capabilities)
        } catch {
            WispLog.error(.smtp, "Connection/auth failed at \(stage) (\(config.host):\(config.port)): \(String(reflecting: error))")
            if error is MailTransportTimeoutError {
                throw SMTPError.connectionFailed("Timed out during \(stage)")
            }
            throw error
        }
    }

    private func authenticate(_ session: SMTPSession, capabilities: SMTPCapabilities) async throws {
        if capabilities.authMechanisms.contains("PLAIN") {
            let credentials = Data("\0\(config.username)\0\(config.password)".utf8).base64EncodedString()
            let resp = try await session.sendCommand("AUTH PLAIN \(credentials)")
            if resp.code == 334 {
                let finalResp = try await session.sendCommand(credentials)
                guard finalResp.code == 235 else {
                    throw SMTPError.authenticationFailed("\(finalResp.code) \(finalResp.message)")
                }
                return
            }
            guard resp.code == 235 else {
                throw SMTPError.authenticationFailed("\(resp.code) \(resp.message)")
            }
        } else if capabilities.authMechanisms.contains("LOGIN") {
            let initResp = try await session.sendCommand("AUTH LOGIN")
            guard initResp.code == 334 else {
                throw SMTPError.authenticationFailed("\(initResp.code) \(initResp.message)")
            }
            let userB64 = Data(config.username.utf8).base64EncodedString()
            let userResp = try await session.sendCommand(userB64)
            guard userResp.code == 334 else {
                throw SMTPError.authenticationFailed("\(userResp.code) \(userResp.message)")
            }
            let passB64 = Data(config.password.utf8).base64EncodedString()
            let passResp = try await session.sendCommand(passB64)
            guard passResp.code == 235 else {
                throw SMTPError.authenticationFailed("\(passResp.code) \(passResp.message)")
            }
        } else {
            throw SMTPError.authenticationFailed("Server does not advertise AUTH PLAIN or AUTH LOGIN")
        }
    }

    // MARK: - RFC 5321 Dot-Stuffing

    static func dotStuff(_ rawMessage: Data) -> Data {
        // Normalize line endings to CRLF, prepend '.' to any line starting with '.', and append ".\r\n".
        let normalized = String(decoding: rawMessage, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var output = Data()
        output.reserveCapacity(rawMessage.count + 16)

        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            // Avoid emitting an extra blank line if input already ended with '\n'
            if index == lines.count - 1 && line.isEmpty {
                break
            }
            if line.hasPrefix(".") {
                output.append(0x2E) // '.'
            }
            output.append(contentsOf: line.utf8)
            output.append(contentsOf: [0x0D, 0x0A])
        }

        output.append(contentsOf: [0x2E, 0x0D, 0x0A]) // ".\r\n"
        return output
    }

    private func sanitizeEnvelopeAddress(_ address: String) -> String {
        address
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    }

    // MARK: - Default Transport (NIOTS + Native TLS / NIOSSL STARTTLS)

    private static func makeDefaultTransportFactory(readIdleTimeout: TimeAmount) -> SMTPTransportFactory {
        { config in
            let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
            let lineHandler = SMTPLineStreamHandler(continuation: continuation)
            let bootstrap = NIOTransportHelpers.makeConnectionBootstrap(
                host: config.host,
                security: config.security
            )

            let channel = try await bootstrap
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try NIOTransportHelpers.installReadIdleTimeout(
                            on: channel.pipeline.syncOperations,
                            timeout: readIdleTimeout
                        )
                        try channel.pipeline.syncOperations.addHandler(lineHandler)
                    }
                }
                .connect(host: config.host, port: config.port)
                .get()

            let upgradeTLS: @Sendable (any Channel, String, Int) async throws -> Void = { channel, hostname, consumedLines in
                try await channel.eventLoop.submit {
                    try lineHandler.validateNoBufferedPlaintext(consumedLines: consumedLines)
                    try NIOTransportHelpers.installTLSHandlerSync(on: channel, serverHostname: hostname)
                }.get()
            }

            return SMTPTransportConnection(
                channel: channel,
                lines: stream,
                upgradeTLS: upgradeTLS
            )
        }
    }
}

private actor SMTPSession {
    nonisolated let channel: any Channel
    private var iterator: AsyncThrowingStream<String, Error>.Iterator
    private(set) var consumedLineCount: Int = 0

    init(channel: any Channel, lines: AsyncThrowingStream<String, Error>) {
        self.channel = channel
        self.iterator = lines.makeAsyncIterator()
    }

    func sendCommand(_ command: String) async throws -> SMTPResponse {
        try await writeRaw(Data("\(command)\r\n".utf8))
        return try await readResponse()
    }

    func writeRaw(_ data: Data) async throws {
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        try await channel.writeAndFlush(buffer).get()
    }

    private func nextLine() async throws -> String? {
        var iter = iterator
        let line = try await iter.next(isolation: #isolation)
        iterator = iter
        if line != nil {
            consumedLineCount += 1
        }
        return line
    }

    func readResponse() async throws -> SMTPResponse {
        var collectedLines: [String] = []
        var expectedCode: Int?

        while let line = try await nextLine() {
            guard line.count >= 3, let code = Int(line.prefix(3)) else {
                throw SMTPError.invalidResponse("Malformed SMTP response line: \(line)")
            }
            if let existing = expectedCode, existing != code {
                throw SMTPError.invalidResponse("Mismatched SMTP response codes \(existing) vs \(code)")
            }
            expectedCode = code

            if line.count == 3 {
                collectedLines.append("")
                return SMTPResponse(code: code, lines: collectedLines)
            }

            let sepIndex = line.index(line.startIndex, offsetBy: 3)
            let sep = line[sepIndex]
            let text = String(line[line.index(after: sepIndex)...])
            collectedLines.append(text)

            if sep == " " {
                return SMTPResponse(code: code, lines: collectedLines)
            } else if sep != "-" {
                throw SMTPError.invalidResponse("Unexpected SMTP separator '\(sep)' in line: \(line)")
            }
        }

        throw SMTPError.disconnected
    }

    func quit() async throws {
        _ = try? await sendCommand("QUIT")
    }
}
