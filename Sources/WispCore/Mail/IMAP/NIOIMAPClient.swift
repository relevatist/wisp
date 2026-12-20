import Foundation
import NIOCore
import NIOIMAP
import NIOIMAPCore

/// Bridge handler that forwards decoded `NIOIMAPCore.Response` events into an `AsyncThrowingStream`.
final class IMAPResponseStreamHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Response

    private let continuation: AsyncThrowingStream<Response, Error>.Continuation
    private let stateLock = NSLock()
    private var yieldedResponseCount: Int = 0

    init(continuation: AsyncThrowingStream<Response, Error>.Continuation) {
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response = unwrapInboundIn(data)
        stateLock.lock()
        yieldedResponseCount += 1
        stateLock.unlock()
        continuation.yield(response)
    }

    func validateNoBufferedResponses(consumedResponses: Int) throws {
        stateLock.lock()
        let extra = yieldedResponseCount - consumedResponses
        stateLock.unlock()
        if extra > 0 {
            throw IMAPError.tlsUpgradeFailed("Unexpected buffered responses before STARTTLS")
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        WispLog.error(.imap, "Channel error: \(String(reflecting: error))")
        continuation.finish(throwing: error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        continuation.finish()
        context.fireChannelInactive()
    }
}

/// Internal transport abstraction allowing deterministic in-process channel injection in tests.
struct IMAPTransportConnection: Sendable {
    let channel: any Channel
    let responses: AsyncThrowingStream<Response, Error>
    let upgradeTLS: @Sendable (any Channel, String, Int) async throws -> Void
}

typealias IMAPTransportFactory = @Sendable (IMAPAccountConfig) async throws -> IMAPTransportConnection

public actor NIOIMAPClient: IMAPClient {
    private let config: IMAPAccountConfig
    private let transportFactory: IMAPTransportFactory

    private var channel: (any Channel)?
    private var responseIterator: AsyncThrowingStream<Response, Error>.Iterator?
    private var capabilities: Set<Capability> = []
    private var selectedMailbox: String?
    private var selectedUIDValidity: UInt32?
    private var tagCounter: Int = 0
    private var consumedResponseCount: Int = 0
    private var isAuthenticated: Bool = false
    private var isBusy: Bool = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(config: IMAPAccountConfig, readIdleTimeout: TimeAmount = .seconds(60)) {
        self.config = config
        self.transportFactory = Self.makeDefaultTransportFactory(readIdleTimeout: readIdleTimeout)
    }

    init(config: IMAPAccountConfig, transportFactory: @escaping IMAPTransportFactory) {
        self.config = config
        self.transportFactory = transportFactory
    }

    deinit {
        if let channel {
            channel.close(promise: nil)
        }
    }

    // MARK: - FIFO Serialization

    private func withSerializedAccess<T>(_ operation: () async throws -> T) async throws -> T {
        if isBusy {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        isBusy = true
        defer {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.resume()
            } else {
                isBusy = false
            }
        }
        return try await operation()
    }

    // MARK: - Connection Lifecycle

    public func disconnect() async {
        try? await withSerializedAccess {
            guard let channel else { return }
            if channel.isActive && isAuthenticated {
                let tag = nextTag()
                _ = try? await sendSimpleCommand(.logout, tag: tag, name: "LOGOUT")
            }
            try? await channel.close().get()
            resetSessionState()
        }
    }

    public func verifyConnection() async throws {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
        }
    }

    private func resetSessionState() {
        channel = nil
        responseIterator = nil
        capabilities = []
        selectedMailbox = nil
        selectedUIDValidity = nil
        consumedResponseCount = 0
        isAuthenticated = false
    }

    private func ensureConnectedAndAuthenticated() async throws {
        if let channel, channel.isActive, isAuthenticated {
            return
        }
        resetSessionState()

        let connection: IMAPTransportConnection
        do {
            connection = try await transportFactory(config)
        } catch let error as IMAPError {
            throw error
        } catch {
            throw IMAPError.connectionFailed(error.localizedDescription)
        }

        self.channel = connection.channel
        self.responseIterator = connection.responses.makeAsyncIterator()

        var stage = "IMAP greeting (check host, port, and IMAPS vs STARTTLS)"
        do {
            // 1. Read server greeting (* OK / * PREAUTH / * BYE)
            var preauthenticated = false
            guard let greeting = try await nextResponse() else {
                throw IMAPError.disconnected
            }
            switch greeting {
            case .untagged(.conditionalState(.ok(let text))):
                if case .capability(let caps) = text.code {
                    capabilities = Set(caps)
                }
            case .untagged(.conditionalState(.preauth(let text))):
                preauthenticated = true
                if case .capability(let caps) = text.code {
                    capabilities = Set(caps)
                }
            case .untagged(.conditionalState(.bye(let text))), .fatal(let text):
                throw IMAPError.connectionFailed(text.text)
            default:
                throw IMAPError.invalidResponse("Unexpected IMAP greeting: \(greeting)")
            }

            if capabilities.isEmpty {
                stage = "IMAP CAPABILITY"
                try await refreshCapabilities()
            }

            // 2. STARTTLS if configured
            if config.security == .starttls {
                guard capabilities.contains(.startTLS) else {
                    throw IMAPError.tlsUpgradeFailed("Server does not advertise STARTTLS capability")
                }
                stage = "IMAP STARTTLS"
                let tag = nextTag()
                _ = try await sendSimpleCommand(.startTLS, tag: tag, name: "STARTTLS")
                do {
                    try await connection.upgradeTLS(connection.channel, config.host, consumedResponseCount)
                } catch let error as IMAPError {
                    throw error
                } catch {
                    throw IMAPError.tlsUpgradeFailed(error.localizedDescription)
                }
                // RFC 3501 Section 6.2.1: discard pre-TLS capabilities and re-fetch after STARTTLS.
                stage = "IMAP post-STARTTLS CAPABILITY (TLS handshake)"
                capabilities = []
                try await refreshCapabilities()
            }

            // 3. Authenticate
            if !preauthenticated {
                stage = "IMAP authentication"
                try await authenticate()
            }
            isAuthenticated = true
        } catch {
            if let ch = self.channel {
                try? await ch.close().get()
            }
            resetSessionState()
            WispLog.error(.imap, "Connection/auth failed at \(stage) (\(config.host):\(config.port)): \(String(reflecting: error))")
            if error is MailTransportTimeoutError {
                throw IMAPError.connectionFailed("Timed out during \(stage)")
            }
            throw error
        }
    }

    private func refreshCapabilities() async throws {
        let tag = nextTag()
        let responses = try await sendSimpleCommand(.capability, tag: tag, name: "CAPABILITY")
        for response in responses {
            if case .untagged(.capabilityData(let caps)) = response {
                capabilities = Set(caps)
            }
        }
    }

    private func authenticate() async throws {
        let supportsPlain = capabilities.contains(.authenticate(.plain))
        let loginDisabled = capabilities.contains(.loginDisabled)

        if supportsPlain || loginDisabled {
            try await authenticatePlain()
        } else {
            try await authenticateLogin()
        }
    }

    private func authenticatePlain() async throws {
        var rawAuth = ByteBuffer()
        rawAuth.writeInteger(UInt8(0))
        rawAuth.writeString(config.username)
        rawAuth.writeInteger(UInt8(0))
        rawAuth.writeString(config.password)

        let tag = nextTag()
        let useInitialResponse = capabilities.contains(.saslIR)
        let command: Command = .authenticate(
            mechanism: .plain,
            initialResponse: useInitialResponse ? InitialResponse(rawAuth) : nil
        )

        guard let channel else { throw IMAPError.disconnected }
        try await channel.writeAndFlush(
            IMAPClientHandler.Message.part(.tagged(TaggedCommand(tag: tag, command: command)))
        ).get()

        while let response = try await nextResponse() {
            switch response {
            case .authenticationChallenge:
                try await channel.writeAndFlush(
                    IMAPClientHandler.Message.part(.continuationResponse(rawAuth))
                ).get()
            case .untagged(.capabilityData(let caps)):
                capabilities = Set(caps)
            case .tagged(let tagged) where tagged.tag == tag:
                switch tagged.state {
                case .ok(let text):
                    if case .capability(let caps) = text.code {
                        capabilities = Set(caps)
                    }
                    return
                case .no(let text):
                    throw IMAPError.authenticationFailed(text.text)
                case .bad(let text):
                    throw IMAPError.authenticationFailed(text.text)
                }
            case .fatal(let text), .untagged(.conditionalState(.bye(let text))):
                throw IMAPError.authenticationFailed(text.text)
            default:
                continue
            }
        }
        throw IMAPError.disconnected
    }

    private func authenticateLogin() async throws {
        let tag = nextTag()
        do {
            let responses = try await sendSimpleCommand(
                .login(username: config.username, password: config.password),
                tag: tag,
                name: "LOGIN"
            )
            for response in responses {
                if case .untagged(.capabilityData(let caps)) = response {
                    capabilities = Set(caps)
                }
            }
        } catch IMAPError.commandFailed(_, _, let message) {
            throw IMAPError.authenticationFailed(message)
        }
    }

    // MARK: - IMAPClient Protocol

    public func listMailboxes() async throws -> [RemoteMailbox] {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            let tag = nextTag()
            let returnOptions: [ReturnOption] = capabilities.contains(.specialUse) ? [.specialUse] : []
            let command: Command = .list(
                nil,
                reference: MailboxName(ByteBuffer()),
                .mailbox(ByteBuffer(string: "*")),
                returnOptions
            )
            let responses = try await sendSimpleCommand(command, tag: tag, name: "LIST")

            var mailboxes: [RemoteMailbox] = []
            for response in responses {
                if case .untagged(.mailboxData(.list(let info))) = response {
                    let name = String(decoding: info.path.name.bytes, as: UTF8.self)
                    let delimiter = info.path.pathSeparator.map { String($0) }
                    let attributes = info.attributes.map { String($0) }
                    mailboxes.append(
                        RemoteMailbox(
                            imapName: name,
                            delimiter: delimiter,
                            attributes: attributes
                        )
                    )
                }
            }
            return mailboxes
        }
    }

    public func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            let tag = nextTag()
            let command: Command = .status(
                mailboxName(mailbox),
                [.uidValidity, .uidNext, .messageCount, .unseenCount]
            )
            let responses = try await sendSimpleCommand(command, tag: tag, name: "STATUS")

            for response in responses {
                if case .untagged(.mailboxData(.status(_, let status))) = response {
                    let mailboxStatus = MailboxStatus(
                        uidValidity: status.uidValidity.map { UInt32($0) } ?? 0,
                        uidNext: status.nextUID?.rawValue ?? 1,
                        messageCount: status.messageCount ?? 0,
                        unseenCount: status.unseenCount ?? 0
                    )
                    if selectedMailbox == mailbox && selectedUIDValidity != mailboxStatus.uidValidity {
                        selectedMailbox = nil
                        selectedUIDValidity = nil
                    }
                    return mailboxStatus
                }
            }
            throw IMAPError.invalidResponse("Missing STATUS response for mailbox \(mailbox)")
        }
    }

    public func fetchEnvelopes(
        mailbox: String,
        uidRange: ClosedRange<UInt32>
    ) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            let uidValidity = try await ensureMailboxSelected(mailbox, readOnly: true)

            guard uidRange.upperBound >= 1 else {
                return (uidValidity: uidValidity, envelopes: [])
            }

            let lowerRaw = max(1, uidRange.lowerBound)
            let upperRaw = max(lowerRaw, uidRange.upperBound)
            let lower = UID(rawValue: lowerRaw)
            let upper = UID(rawValue: upperRaw)
            let set = LastCommandSet<UID>.set(MessageIdentifierSetNonEmpty(set: MessageIdentifierSet(lower...upper))!)

            let attributes: [FetchAttribute] = [
                .uid,
                .flags,
                .internalDate,
                .bodySection(
                    peek: true,
                    .headerFields(["FROM", "TO", "CC", "SUBJECT", "DATE", "MESSAGE-ID", "CONTENT-TYPE"]),
                    nil
                ),
            ]
            let tag = nextTag()
            let responses = try await sendSimpleCommand(.uidFetch(set, attributes, []), tag: tag, name: "UID FETCH")

            var envelopes: [RemoteEnvelope] = []
            var currentUID: UInt32?
            var currentFlags: MessageFlags = []
            var currentEnvelope: Envelope?
            var currentHeaderBytes = Data()
            var isCollectingHeaders = false
            var currentHasAttachments = false
            var currentInternalDate: Date?
            var inFetch = false

            func flushCurrent() {
                guard inFetch, let uid = currentUID else { return }

                let fromStr: String
                let toStr: String
                let ccStr: String?
                let subjectStr: String
                let date: Date
                let messageId: String?
                var hasAttachments = currentHasAttachments

                if !currentHeaderBytes.isEmpty {
                    let rawHeaders = String(decoding: currentHeaderBytes, as: UTF8.self)
                    let headers = MIMEParser.parseHeaders(rawHeaders)
                    fromStr = headers["from"].map { MIMEParser.decodeHeaderValue($0) } ?? ""
                    toStr = headers["to"].map { MIMEParser.decodeHeaderValue($0) } ?? ""
                    if let rawCc = headers["cc"] {
                        let decodedCc = MIMEParser.decodeHeaderValue(rawCc)
                        ccStr = decodedCc.isEmpty ? nil : decodedCc
                    } else {
                        ccStr = nil
                    }
                    subjectStr = headers["subject"].map { MIMEParser.decodeHeaderValue($0) } ?? ""
                    if let rawDate = headers["date"], let parsed = Self.envelopeDateParser.parse(rawDate) {
                        date = parsed
                    } else {
                        date = currentInternalDate ?? Date(timeIntervalSince1970: 0)
                    }
                    if let rawMsgId = headers["message-id"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawMsgId.isEmpty {
                        messageId = rawMsgId
                    } else {
                        messageId = nil
                    }
                    if let contentType = headers["content-type"]?.lowercased(),
                       contentType.contains("multipart/mixed") {
                        hasAttachments = true
                    }
                } else {
                    let env = currentEnvelope
                    fromStr = formatAddressList(env?.from ?? [])
                    toStr = formatAddressList(env?.to ?? [])
                    let ccList = formatAddressList(env?.cc ?? [])
                    ccStr = ccList.isEmpty ? nil : ccList
                    subjectStr = env?.subject.map {
                        MIMEParser.decodeHeaderValue(String(decoding: $0.readableBytesView, as: UTF8.self))
                    } ?? ""
                    date = parseEnvelopeDate(env?.date) ?? currentInternalDate ?? Date(timeIntervalSince1970: 0)
                    messageId = env?.messageID.map { String($0) }
                }

                envelopes.append(
                    RemoteEnvelope(
                        uid: uid,
                        messageIdHeader: messageId,
                        from: fromStr,
                        to: toStr,
                        cc: ccStr,
                        subject: subjectStr,
                        date: date,
                        flags: currentFlags,
                        hasAttachments: hasAttachments
                    )
                )
                currentUID = nil
                currentFlags = []
                currentEnvelope = nil
                currentHeaderBytes.removeAll(keepingCapacity: true)
                isCollectingHeaders = false
                currentHasAttachments = false
                currentInternalDate = nil
                inFetch = false
            }

            for response in responses {
                guard case .fetch(let fetch) = response else { continue }
                switch fetch {
                case .start:
                    flushCurrent()
                    inFetch = true
                case .startUID(let uid):
                    flushCurrent()
                    inFetch = true
                    currentUID = uid.rawValue
                case .simpleAttribute(let attr):
                    switch attr {
                    case .uid(let uid):
                        currentUID = uid.rawValue
                    case .flags(let flags):
                        currentFlags = Self.toMessageFlags(flags)
                    case .envelope(let envelope):
                        currentEnvelope = envelope
                    case .body(let body, _):
                        if case .valid(let structure) = body {
                            currentHasAttachments = Self.bodyStructureHasAttachments(structure)
                        }
                    case .internalDate(let serverDate):
                        currentInternalDate = Self.parseServerDate(serverDate)
                    default:
                        break
                    }
                case .streamingBegin(let kind, _):
                    if case .body = kind {
                        isCollectingHeaders = true
                        currentHeaderBytes.removeAll(keepingCapacity: true)
                    }
                case .streamingBytes(let buffer):
                    if isCollectingHeaders {
                        currentHeaderBytes.append(contentsOf: buffer.readableBytesView)
                    }
                case .streamingEnd:
                    isCollectingHeaders = false
                case .finish:
                    flushCurrent()
                }
            }
            flushCurrent()

            return (uidValidity: uidValidity, envelopes: envelopes)
        }
    }

    public func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            _ = try await ensureMailboxSelected(mailbox, readOnly: true)

            guard uid > 0 else {
                throw IMAPError.messageNotFound(uid: uid)
            }
            let imapUID = UID(rawValue: uid)
            let set = LastCommandSet<UID>.set(MessageIdentifierSetNonEmpty(set: MessageIdentifierSet(imapUID))!)
            let tag = nextTag()
            let responses = try await sendSimpleCommand(
                .uidFetch(set, [.bodySection(peek: true, .complete, nil)], []),
                tag: tag,
                name: "UID FETCH BODY"
            )

            var rawData = Data()
            var foundBody = false

            for response in responses {
                guard case .fetch(let fetch) = response else { continue }
                switch fetch {
                case .streamingBegin(kind: .body, byteCount: let count):
                    foundBody = true
                    rawData.reserveCapacity(count)
                case .streamingBytes(let buffer):
                    rawData.append(contentsOf: buffer.readableBytesView)
                default:
                    break
                }
            }

            guard foundBody else {
                throw IMAPError.messageNotFound(uid: uid)
            }
            return MIMEParser.parse(rawData)
        }
    }

    public func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            _ = try await ensureMailboxSelected(mailbox, readOnly: true)

            guard uid > 0 else {
                throw IMAPError.attachmentNotFound(uid: uid, partId: partId)
            }
            let rawSegments = partId.split(separator: ".", omittingEmptySubsequences: false)
            let partNumbers = rawSegments.compactMap { Int($0) }
            guard !rawSegments.isEmpty,
                  partNumbers.count == rawSegments.count,
                  partNumbers.allSatisfy({ $0 > 0 }) else {
                throw IMAPError.attachmentNotFound(uid: uid, partId: partId)
            }

            let imapUID = UID(rawValue: uid)
            let part = SectionSpecifier.Part(partNumbers)
            let mimeSection = SectionSpecifier(part: part, kind: .MIMEHeader)
            let bodySection = SectionSpecifier(part: part, kind: .complete)

            let set = LastCommandSet<UID>.set(MessageIdentifierSetNonEmpty(set: MessageIdentifierSet(imapUID))!)
            let tag = nextTag()
            let responses = try await sendSimpleCommand(
                .uidFetch(
                    set,
                    [
                        .bodySection(peek: true, mimeSection, nil),
                        .bodySection(peek: true, bodySection, nil),
                    ],
                    []
                ),
                tag: tag,
                name: "UID FETCH ATTACHMENT"
            )

            var mimeHeaderData = Data()
            var partBodyData = Data()
            var foundBody = false
            var activeSectionIsMIME = false

            for response in responses {
                guard case .fetch(let fetch) = response else { continue }
                switch fetch {
                case .streamingBegin(kind: .body(let section, _), byteCount: let count):
                    if section.kind == .MIMEHeader {
                        activeSectionIsMIME = true
                        mimeHeaderData.reserveCapacity(count)
                    } else {
                        activeSectionIsMIME = false
                        foundBody = true
                        partBodyData.reserveCapacity(count)
                    }
                case .streamingBytes(let buffer):
                    if activeSectionIsMIME {
                        mimeHeaderData.append(contentsOf: buffer.readableBytesView)
                    } else {
                        partBodyData.append(contentsOf: buffer.readableBytesView)
                    }
                default:
                    break
                }
            }

            guard foundBody else {
                throw IMAPError.attachmentNotFound(uid: uid, partId: partId)
            }

            let mimeHeaderString = String(data: mimeHeaderData, encoding: .utf8)
                ?? String(data: mimeHeaderData, encoding: .isoLatin1)
                ?? ""
            let headers = MIMEParser.parseHeaders(mimeHeaderString)
            let transferEncoding = headers["content-transfer-encoding"]
            return MIMEParser.decodePartData(partBodyData, transferEncoding: transferEncoding)
        }
    }

    public func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {
        guard let uidSet = makeUIDSet(uids) else { return }
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            _ = try await ensureMailboxSelected(mailbox, readOnly: false)

            if !add.isEmpty {
                let tag = nextTag()
                let storeFlags = StoreFlags.add(silent: true, list: Self.toIMAPFlags(add))
                _ = try await sendSimpleCommand(
                    .uidStore(uidSet, [], .flags(storeFlags)),
                    tag: tag,
                    name: "UID STORE +FLAGS"
                )
            }

            if !remove.isEmpty {
                let tag = nextTag()
                let storeFlags = StoreFlags.remove(silent: true, list: Self.toIMAPFlags(remove))
                _ = try await sendSimpleCommand(
                    .uidStore(uidSet, [], .flags(storeFlags)),
                    tag: tag,
                    name: "UID STORE -FLAGS"
                )
            }
        }
    }

    public func move(mailbox: String, uids: [UInt32], to destination: String) async throws {
        _ = try await moveWithUIDMapping(mailbox: mailbox, uids: uids, to: destination)
    }

    public func moveWithUIDMapping(
        mailbox: String,
        uids: [UInt32],
        to destination: String
    ) async throws -> [UInt32: UInt32] {
        guard let uidSet = makeUIDSet(uids) else { return [:] }
        return try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            _ = try await ensureMailboxSelected(mailbox, readOnly: false)

            let dest = mailboxName(destination)
            let expectedCount = uids.filter { $0 > 0 }.count

            if capabilities.contains(.move) {
                let tag = nextTag()
                let responses = try await sendSimpleCommand(.uidMove(uidSet, dest), tag: tag, name: "UID MOVE")
                return Self.extractCopyUIDMapping(from: responses, expectedCount: expectedCount)
            } else {
                let copyTag = nextTag()
                let copyResponses = try await sendSimpleCommand(.uidCopy(uidSet, dest), tag: copyTag, name: "UID COPY")
                let mapping = Self.extractCopyUIDMapping(from: copyResponses, expectedCount: expectedCount)

                let storeTag = nextTag()
                let deleteFlags = StoreFlags.add(silent: true, list: [.deleted])
                _ = try await sendSimpleCommand(
                    .uidStore(uidSet, [], .flags(deleteFlags)),
                    tag: storeTag,
                    name: "UID STORE +FLAGS"
                )

                try await expungeUIDs(uidSet)
                return mapping
            }
        }
    }

    public func delete(mailbox: String, uids: [UInt32]) async throws {
        guard let uidSet = makeUIDSet(uids) else { return }
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            _ = try await ensureMailboxSelected(mailbox, readOnly: false)

            let storeTag = nextTag()
            let deleteFlags = StoreFlags.add(silent: true, list: [.deleted])
            _ = try await sendSimpleCommand(
                .uidStore(uidSet, [], .flags(deleteFlags)),
                tag: storeTag,
                name: "UID STORE +FLAGS"
            )

            try await expungeUIDs(uidSet)
        }
    }

    public func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {
        try await withSerializedAccess {
            try await ensureConnectedAndAuthenticated()
            guard let channel else { throw IMAPError.disconnected }

            let tag = nextTag()
            let imapFlags = Self.toIMAPFlags(flags)
            let options = AppendOptions(flagList: imapFlags, internalDate: nil, extensions: [:])
            let appendMsg = AppendMessage(options: options, data: AppendData(byteCount: rawMessage.count))
            let buffer = ByteBuffer(bytes: rawMessage)

            // Write the append stream parts without awaiting intermediate promises, because
            // IMAPClientHandler holds literal bytes until the server sends `+` continuation.
            channel.write(IMAPClientHandler.Message.part(.append(.start(tag: tag, appendingTo: mailboxName(mailbox)))), promise: nil)
            channel.write(IMAPClientHandler.Message.part(.append(.beginMessage(message: appendMsg))), promise: nil)
            channel.write(IMAPClientHandler.Message.part(.append(.messageBytes(buffer))), promise: nil)
            channel.write(IMAPClientHandler.Message.part(.append(.endMessage)), promise: nil)
            channel.writeAndFlush(IMAPClientHandler.Message.part(.append(.finish)), promise: nil)

            _ = try await readUntilTagged(tag: tag, commandName: "APPEND")
        }
    }

    private func expungeUIDs(_ uidSet: LastCommandSet<UID>) async throws {
        let expungeTag = nextTag()
        if capabilities.contains(.uidPlus) {
            _ = try await sendSimpleCommand(.uidExpunge(uidSet), tag: expungeTag, name: "UID EXPUNGE")
        } else {
            _ = try await sendSimpleCommand(.expunge, tag: expungeTag, name: "EXPUNGE")
        }
    }

    // MARK: - Command Execution Helpers

    private func ensureMailboxSelected(_ mailbox: String, readOnly: Bool) async throws -> UInt32 {
        if selectedMailbox == mailbox, let uidValidity = selectedUIDValidity, readOnly {
            return uidValidity
        }
        // Per RFC 3501, a failed EXAMINE/SELECT leaves the connection in Authenticated state.
        selectedMailbox = nil
        selectedUIDValidity = nil

        let tag = nextTag()
        let command: Command = readOnly ? .examine(mailboxName(mailbox)) : .select(mailboxName(mailbox))
        let name = readOnly ? "EXAMINE" : "SELECT"
        let responses = try await sendSimpleCommand(command, tag: tag, name: name)

        var uidValidity: UInt32 = 0
        for response in responses {
            if case .untagged(.conditionalState(.ok(let text))) = response,
               case .uidValidity(let validity) = text.code {
                uidValidity = UInt32(validity)
            }
        }
        selectedMailbox = mailbox
        selectedUIDValidity = uidValidity
        return uidValidity
    }

    private func sendSimpleCommand(_ command: Command, tag: Command.Tag, name: String) async throws -> [Response] {
        guard let channel else { throw IMAPError.disconnected }
        do {
            try await channel.writeAndFlush(
                IMAPClientHandler.Message.part(.tagged(TaggedCommand(tag: tag, command: command)))
            ).get()
        } catch {
            await closeAndResetSession()
            throw error
        }
        return try await readUntilTagged(tag: tag, commandName: name)
    }

    private func readUntilTagged(tag: Command.Tag, commandName: String) async throws -> [Response] {
        var collected: [Response] = []
        while true {
            let next: Response?
            do {
                next = try await nextResponse()
            } catch {
                WispLog.error(.imap, "Read failed during \(commandName) (mailbox=\(selectedMailbox ?? "none")): \(String(reflecting: error))")
                await closeAndResetSession()
                throw error
            }
            guard let response = next else { break }
            switch response {
            case .tagged(let tagged) where tagged.tag == tag:
                switch tagged.state {
                case .ok(let text):
                    if case .capability(let caps) = text.code {
                        capabilities = Set(caps)
                    }
                    collected.append(response)
                    return collected
                case .no(let text):
                    throw IMAPError.commandFailed(command: commandName, status: "NO", message: text.text)
                case .bad(let text):
                    throw IMAPError.commandFailed(command: commandName, status: "BAD", message: text.text)
                }
            case .fatal(let text), .untagged(.conditionalState(.bye(let text))):
                await closeAndResetSession()
                throw IMAPError.commandFailed(command: commandName, status: "BYE", message: text.text)
            default:
                collected.append(response)
            }
        }
        await closeAndResetSession()
        throw IMAPError.disconnected
    }

    private static func extractCopyUIDMapping(
        from responses: [Response],
        expectedCount: Int
    ) -> [UInt32: UInt32] {
        let maxExpanded = max(expectedCount * 4, 1024)
        var mapping: [UInt32: UInt32] = [:]

        for response in responses {
            let code: ResponseTextCode?
            switch response {
            case .untagged(.conditionalState(.ok(let text))):
                code = text.code
            case .tagged(let tagged):
                if case .ok(let text) = tagged.state {
                    code = text.code
                } else {
                    code = nil
                }
            default:
                code = nil
            }

            guard case .uidCopy(let copyData) = code else { continue }
            guard let sources = expandUIDRanges(copyData.sourceUIDs, limit: maxExpanded),
                  let destinations = expandUIDRanges(copyData.destinationUIDs, limit: maxExpanded),
                  sources.count == destinations.count else {
                continue
            }
            for (src, dst) in zip(sources, destinations) {
                mapping[src] = dst
            }
        }

        return mapping
    }

    private static func expandUIDRanges(_ ranges: [UIDRange], limit: Int) -> [UInt32]? {
        var expanded: [UInt32] = []
        for uidRange in ranges {
            let lower = uidRange.range.lowerBound.rawValue
            let upper = uidRange.range.upperBound.rawValue
            guard upper >= lower else { continue }
            let count = Int(upper - lower) + 1
            if expanded.count + count > limit {
                return nil
            }
            expanded.reserveCapacity(expanded.count + count)
            for value in lower...upper {
                expanded.append(value)
            }
        }
        return expanded
    }

    private func closeAndResetSession() async {
        if let channel {
            try? await channel.close().get()
        }
        resetSessionState()
    }

    private func nextResponse() async throws -> Response? {
        guard var iterator = responseIterator else { return nil }
        let next = try await iterator.next(isolation: #isolation)
        responseIterator = iterator
        if next != nil {
            consumedResponseCount += 1
        }
        return next
    }

    private func nextTag() -> Command.Tag {
        tagCounter += 1
        return Command.Tag(String(format: "A%04d", tagCounter))!
    }

    private func mailboxName(_ name: String) -> MailboxName {
        MailboxName(ByteBuffer(string: name))
    }

    private func makeUIDSet(_ uids: [UInt32]) -> LastCommandSet<UID>? {
        let valid = uids.filter { $0 > 0 }.sorted().map { UID(rawValue: $0) }
        guard !valid.isEmpty else { return nil }
        var set = MessageIdentifierSet<UID>()
        for uid in valid {
            set.insert(uid)
        }
        guard let nonEmpty = MessageIdentifierSetNonEmpty(set: set) else { return nil }
        return .set(nonEmpty)
    }

    // MARK: - Default Transport (NIOTS + Native TLS / NIOSSL STARTTLS)

    private static func makeDefaultTransportFactory(readIdleTimeout: TimeAmount) -> IMAPTransportFactory {
        { config in
            let (stream, continuation) = AsyncThrowingStream<Response, Error>.makeStream()
            let responseHandler = IMAPResponseStreamHandler(continuation: continuation)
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
                        let parserOptions = ResponseParser.Options(
                            bufferLimit: 256 * 1024,
                            literalSizeLimit: 256 * 1024
                        )
                        try channel.pipeline.syncOperations.addHandler(
                            IMAPClientHandler(parserOptions: parserOptions, maximumBufferSize: 1024 * 1024)
                        )
                        try channel.pipeline.syncOperations.addHandler(responseHandler)
                    }
                }
                .connect(host: config.host, port: config.port)
                .get()

            let upgradeTLS: @Sendable (any Channel, String, Int) async throws -> Void = { channel, hostname, consumed in
                try await channel.eventLoop.submit {
                    try responseHandler.validateNoBufferedResponses(consumedResponses: consumed)
                    try NIOTransportHelpers.installTLSHandlerSync(on: channel, serverHostname: hostname)
                }.get()
            }

            return IMAPTransportConnection(
                channel: channel,
                responses: stream,
                upgradeTLS: upgradeTLS
            )
        }
    }

    // MARK: - Conversion Helpers

    private static func toMessageFlags(_ flags: [Flag]) -> MessageFlags {
        var result: MessageFlags = []
        for flag in flags {
            switch flag {
            case .seen: result.insert(.seen)
            case .flagged: result.insert(.flagged)
            case .answered: result.insert(.answered)
            case .deleted: result.insert(.deleted)
            case .draft: result.insert(.draft)
            default: break
            }
        }
        return result
    }

    private static func toIMAPFlags(_ flags: MessageFlags) -> [Flag] {
        var list: [Flag] = []
        if flags.contains(.seen) { list.append(.seen) }
        if flags.contains(.flagged) { list.append(.flagged) }
        if flags.contains(.answered) { list.append(.answered) }
        if flags.contains(.deleted) { list.append(.deleted) }
        if flags.contains(.draft) { list.append(.draft) }
        return list
    }

    private static func bodyStructureHasAttachments(_ structure: BodyStructure) -> Bool {
        switch structure {
        case .singlepart(let single):
            if let disposition = single.extension?.dispositionAndLanguage?.disposition {
                if disposition.kind.rawValue.lowercased() == "attachment" {
                    return true
                }
                if disposition.parameters.keys.contains(where: { $0.lowercased() == "filename" }) {
                    return true
                }
            }
            switch single.kind {
            case .basic:
                return true
            case .message(let msg):
                return bodyStructureHasAttachments(msg.body)
            case .text:
                return false
            }
        case .multipart(let multi):
            return multi.parts.contains(where: bodyStructureHasAttachments)
        }
    }

    private func formatSingleAddress(_ addr: NIOIMAPCore.EmailAddress) -> String {
        let mailbox = addr.mailbox.map { String(decoding: $0.readableBytesView, as: UTF8.self) } ?? ""
        let host = addr.host.map { String(decoding: $0.readableBytesView, as: UTF8.self) } ?? ""
        let email = host.isEmpty ? mailbox : "\(mailbox)@\(host)"
        if let nameBuf = addr.personName {
            let rawName = String(decoding: nameBuf.readableBytesView, as: UTF8.self)
            let decodedName = MIMEParser.decodeHeaderValue(rawName).trimmingCharacters(in: .whitespaces)
            if !decodedName.isEmpty {
                return "\(decodedName) <\(email)>"
            }
        }
        return email
    }

    private func formatAddressList(_ elements: [EmailAddressListElement]) -> String {
        var formatted: [String] = []
        for element in elements {
            switch element {
            case .singleAddress(let addr):
                formatted.append(formatSingleAddress(addr))
            case .group(let group):
                let children = group.children.map(formatSingleAddress).joined(separator: ", ")
                if !children.isEmpty {
                    formatted.append(children)
                }
            }
        }
        return formatted.joined(separator: ", ")
    }

    private static let envelopeDateParser = LockedEnvelopeDateParser()

    private func parseEnvelopeDate(_ internetDate: InternetMessageDate?) -> Date? {
        guard let internetDate else { return nil }
        return Self.envelopeDateParser.parse(String(internetDate))
    }

    private static func parseServerDate(_ serverDate: ServerMessageDate) -> Date? {
        let components = serverDate.components
        var dateComponents = DateComponents()
        dateComponents.year = components.year
        dateComponents.month = components.month
        dateComponents.day = components.day
        dateComponents.hour = components.hour
        dateComponents.minute = components.minute
        dateComponents.second = components.second
        dateComponents.timeZone = TimeZone(secondsFromGMT: components.zoneMinutes * 60)
        return Calendar(identifier: .gregorian).date(from: dateComponents)
    }
}

private final class LockedEnvelopeDateParser: @unchecked Sendable {
    private let lock = NSLock()
    private let formatters: [DateFormatter]

    init() {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss zzz",
        ]
        self.formatters = formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter
        }
    }

    func parse(_ raw: String) -> Date? {
        let cleaned = stripTrailingComment(raw)
        lock.lock()
        defer { lock.unlock() }
        for formatter in formatters {
            if let date = formatter.date(from: cleaned) {
                return date
            }
        }
        return nil
    }

    private func stripTrailingComment(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let openParen = trimmed.lastIndex(of: "(") else {
            return trimmed
        }
        return trimmed[..<openParen].trimmingCharacters(in: .whitespaces)
    }
}
