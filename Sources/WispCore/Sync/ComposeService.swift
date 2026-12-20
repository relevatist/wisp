import Foundation
import UniformTypeIdentifiers

public struct SendResult: Sendable, Equatable {
    public var sentAppendWarning: String?

    public init(sentAppendWarning: String? = nil) {
        self.sentAppendWarning = sentAppendWarning
    }
}

public enum ComposeError: Error, LocalizedError, Sendable, Equatable {
    case accountNotFound(UUID)
    case missingPassword(accountName: String)
    case noRecipients
    case invalidRecipient(String)
    case attachmentReadFailed(path: String, reason: String)
    case sentMailboxNotFound(accountName: String)

    public var errorDescription: String? {
        switch self {
        case .accountNotFound(let id):
            return "Account \(id.uuidString) could not be found."
        case .missingPassword(let accountName):
            return "No password stored in Keychain for \(accountName)."
        case .noRecipients:
            return "Add at least one recipient before sending."
        case .invalidRecipient(let raw):
            return "Invalid email address: \(raw)"
        case .attachmentReadFailed(let path, let reason):
            let filename = URL(fileURLWithPath: path).lastPathComponent
            return "Could not read attachment \(filename): \(reason)"
        case .sentMailboxNotFound(let accountName):
            return "Message was sent, but no Sent folder was found for \(accountName)."
        }
    }
}

public final class ComposeService: Sendable {
    private let mailStore: any MailStore
    private let secretStore: any SecretStore
    private let syncEngine: SyncEngine
    private let smtpClientFactory: SMTPClientFactory

    public init(
        mailStore: any MailStore,
        secretStore: any SecretStore,
        syncEngine: SyncEngine,
        smtpClientFactory: @escaping SMTPClientFactory = { NativeSMTPClient(config: $0) }
    ) {
        self.mailStore = mailStore
        self.secretStore = secretStore
        self.syncEngine = syncEngine
        self.smtpClientFactory = smtpClientFactory
    }

    // MARK: - Draft Builders

    public func newDraft(accountId: UUID) -> Draft {
        Draft(accountId: accountId)
    }

    public func replyDraft(to message: Message, account: Account, replyAll: Bool) -> Draft {
        let ownEmail = account.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawFrom = message.from.trimmingCharacters(in: .whitespacesAndNewlines)

        let toString: String
        let ccString: String?

        if replyAll {
            toString = rawFrom
            var seenEmails = Set<String>()
            if !ownEmail.isEmpty {
                seenEmails.insert(ownEmail)
            }
            for addr in Self.parseAddressesBestEffort(rawFrom) {
                seenEmails.insert(addr.address.lowercased())
            }

            var ccAddresses: [String] = []
            for rawField in [message.to, message.cc ?? ""] {
                for addr in Self.parseAddressesBestEffort(rawField) {
                    let normalized = addr.address.lowercased()
                    if seenEmails.insert(normalized).inserted {
                        ccAddresses.append(Self.formatAddressForHeader(addr))
                    }
                }
            }
            ccString = ccAddresses.isEmpty ? nil : ccAddresses.joined(separator: ", ")
        } else {
            toString = rawFrom
            ccString = nil
        }

        let subject = Self.prefixedSubject(message.subject, prefix: "Re:")
        let inReplyTo = message.messageIdHeader?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedInReplyTo = (inReplyTo?.isEmpty == false) ? inReplyTo : nil

        let sourceBody = Self.plainBodySource(for: message)
        let dateText = Self.quoteDateFormatter.string(from: message.date)
        let senderText = rawFrom.isEmpty ? "Unknown" : rawFrom
        let quotedLines = Self.quoteText(sourceBody)
        let body = "\n\nOn \(dateText), \(senderText) wrote:\n\(quotedLines)"

        return Draft(
            accountId: account.id,
            to: toString,
            cc: ccString,
            bcc: nil,
            subject: subject,
            plainBody: body,
            attachmentPaths: [],
            inReplyTo: resolvedInReplyTo
        )
    }

    public func forwardDraft(of message: Message, account: Account) -> Draft {
        let subject = Self.prefixedSubject(message.subject, prefix: "Fwd:")
        let dateText = Self.quoteDateFormatter.string(from: message.date)
        let sourceBody = Self.plainBodySource(for: message)

        var headerLines = [
            "---------- Forwarded message ----------",
            "From: \(message.from)",
            "Date: \(dateText)",
            "Subject: \(message.subject)",
            "To: \(message.to)",
        ]
        if let cc = message.cc?.trimmingCharacters(in: .whitespacesAndNewlines), !cc.isEmpty {
            headerLines.append("Cc: \(cc)")
        }

        let body = "\n\n" + headerLines.joined(separator: "\n") + "\n\n" + sourceBody

        return Draft(
            accountId: account.id,
            to: "",
            cc: nil,
            bcc: nil,
            subject: subject,
            plainBody: body,
            attachmentPaths: [],
            inReplyTo: nil
        )
    }

    // MARK: - Draft Persistence

    public func saveDraft(_ draft: Draft) async throws -> Draft {
        var toSave = draft
        toSave.updatedAt = Date()
        return try await mailStore.saveDraft(toSave)
    }

    public func deleteDraft(id: Int64) async throws {
        try await mailStore.deleteDraft(id: id)
    }

    public func fetchDrafts(accountId: UUID? = nil) async throws -> [Draft] {
        try await mailStore.fetchDrafts(accountId: accountId)
    }

    // MARK: - Sending

    @discardableResult
    public func send(draft: Draft) async throws -> SendResult {
        let persistedDraft = try await saveDraft(draft)

        let toAddresses = try Self.parseAddresses(persistedDraft.to)
        let ccAddresses = try Self.parseAddresses(persistedDraft.cc)
        let bccAddresses = try Self.parseAddresses(persistedDraft.bcc)

        guard !(toAddresses.isEmpty && ccAddresses.isEmpty && bccAddresses.isEmpty) else {
            throw ComposeError.noRecipients
        }

        let accounts = try await mailStore.fetchAccounts()
        guard let account = accounts.first(where: { $0.id == persistedDraft.accountId }) else {
            throw ComposeError.accountNotFound(persistedDraft.accountId)
        }

        guard let password = try await secretStore.readPassword(forAccountId: account.id),
              !password.isEmpty else {
            throw ComposeError.missingPassword(accountName: account.displayName)
        }

        let attachments = try Self.loadAttachments(from: persistedDraft.attachmentPaths)

        let fromAddress = EmailAddress(
            displayName: account.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : account.displayName,
            address: account.email
        )
        let domain = account.email.split(separator: "@").last.map(String.init) ?? "wisp.local"
        let messageId = "<\(UUID().uuidString.lowercased())@\(domain)>"
        let inReplyTo = persistedDraft.inReplyTo?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedInReplyTo = (inReplyTo?.isEmpty == false) ? inReplyTo : nil
        let references = resolvedInReplyTo.map { [$0] } ?? []

        let outgoing = OutgoingMIMEMessage(
            from: fromAddress,
            to: toAddresses,
            cc: ccAddresses,
            bcc: bccAddresses,
            subject: persistedDraft.subject,
            plainBody: persistedDraft.plainBody,
            attachments: attachments,
            inReplyTo: resolvedInReplyTo,
            references: references,
            messageId: messageId,
            date: Date()
        )

        let smtpConfig = SMTPAccountConfig(account: account, password: password)
        let smtpClient = smtpClientFactory(smtpConfig)
        do {
            try await smtpClient.send(outgoing)
        } catch {
            WispLog.error(.compose, "SMTP send failed for \(account.displayName): \(String(reflecting: error))")
            throw error
        }
        WispLog.info(.compose, "SMTP send succeeded for \(account.displayName) (recipients=\(outgoing.allEnvelopeRecipients.count), attachments=\(attachments.count), appendToSent=\(account.appendToSent))")

        // SMTP delivery is the point of no return: remove the local draft immediately so
        // a failed Sent append cannot trigger a duplicate SMTP send on retry.
        if let draftId = persistedDraft.id {
            try? await mailStore.deleteDraft(id: draftId)
        }

        var sentAppendWarning: String?
        if account.appendToSent {
            do {
                let mailboxes = try await mailStore.fetchMailboxes(accountId: account.id)
                guard let sentMailbox = Mailbox.sortedByPriority(mailboxes).first(where: { $0.role == .sent }) else {
                    throw ComposeError.sentMailboxNotFound(accountName: account.displayName)
                }
                let rawMessage = MIMEBuilder.build(outgoing)
                let sentImapName = sentMailbox.imapName
                try await syncEngine.runInteractive(accountId: account.id) { client in
                    try await client.append(mailbox: sentImapName, rawMessage: rawMessage, flags: [.seen])
                }
            } catch {
                WispLog.warning(.compose, "Sent append failed after SMTP success for \(account.displayName): \(String(reflecting: error))")
                sentAppendWarning = "Message sent, but saving to Sent failed: \(error.localizedDescription)"
            }
        }

        return SendResult(sentAppendWarning: sentAppendWarning)
    }

    // MARK: - Address Parsing & Attachments

    public static func parseAddresses(_ raw: String?) throws -> [EmailAddress] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let tokens = splitAddressList(trimmed)
        var result: [EmailAddress] = []
        result.reserveCapacity(tokens.count)

        for token in tokens {
            let parsed = try parseSingleAddress(token)
            result.append(parsed)
        }
        return result
    }

    public static func guessMIMEType(for url: URL) -> String {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty,
           let utType = UTType(filenameExtension: ext),
           let mime = utType.preferredMIMEType {
            return mime
        }
        switch ext.lowercased() {
        case "txt", "log": return "text/plain"
        case "csv": return "text/csv"
        case "html", "htm": return "text/html"
        case "json": return "application/json"
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }

    private static func loadAttachments(from paths: [String]) throws -> [OutgoingAttachment] {
        var result: [OutgoingAttachment] = []
        result.reserveCapacity(paths.count)

        for path in paths {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: trimmed)
            do {
                let data = try Data(contentsOf: url)
                let mimeType = guessMIMEType(for: url)
                let filename = url.lastPathComponent.isEmpty ? "attachment.bin" : url.lastPathComponent
                result.append(OutgoingAttachment(filename: filename, mimeType: mimeType, data: data))
            } catch {
                throw ComposeError.attachmentReadFailed(
                    path: trimmed,
                    reason: error.localizedDescription
                )
            }
        }
        return result
    }

    private static func parseAddressesBestEffort(_ raw: String) -> [EmailAddress] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return splitAddressList(trimmed).compactMap { try? parseSingleAddress($0) }
    }

    private static func splitAddressList(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        var angleDepth = 0

        for char in input {
            if escaped {
                current.append(char)
                escaped = false
                continue
            }
            if char == "\\" && inQuotes {
                current.append(char)
                escaped = true
                continue
            }
            if char == "\"" {
                inQuotes.toggle()
                current.append(char)
                continue
            }
            if !inQuotes {
                if char == "<" {
                    angleDepth += 1
                } else if char == ">", angleDepth > 0 {
                    angleDepth -= 1
                } else if (char == "," || char == ";") && angleDepth == 0 {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        tokens.append(trimmed)
                    }
                    current = ""
                    continue
                }
            }
            current.append(char)
        }

        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            tokens.append(trailing)
        }
        return tokens
    }

    private static func parseSingleAddress(_ token: String) throws -> EmailAddress {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ComposeError.invalidRecipient(token)
        }

        if let openAngle = trimmed.lastIndex(of: "<"),
           let closeAngle = trimmed.lastIndex(of: ">"),
           openAngle < closeAngle {
            let emailPart = String(trimmed[trimmed.index(after: openAngle)..<closeAngle])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEmailSyntax(emailPart) else {
                throw ComposeError.invalidRecipient(token)
            }
            var namePart = String(trimmed[..<openAngle])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("\""), namePart.hasSuffix("\""), namePart.count >= 2 {
                namePart = String(namePart.dropFirst().dropLast())
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return EmailAddress(displayName: namePart.isEmpty ? nil : namePart, address: emailPart)
        }

        guard isValidEmailSyntax(trimmed) else {
            throw ComposeError.invalidRecipient(token)
        }
        return EmailAddress(displayName: nil, address: trimmed)
    }

    private static func isValidEmailSyntax(_ address: String) -> Bool {
        guard !address.isEmpty,
              !address.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return false
        }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return false
        }
        return true
    }

    private static func formatAddressForHeader(_ email: EmailAddress) -> String {
        guard let name = email.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return email.address
        }
        if name.contains(",") || name.contains("\"") {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(email.address)>"
        }
        return "\(name) <\(email.address)>"
    }

    private static func prefixedSubject(_ subject: String, prefix: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return prefix }
        let lower = trimmed.lowercased()
        let lowerPrefix = prefix.lowercased()
        if lower.hasPrefix(lowerPrefix) {
            return trimmed
        }
        if lowerPrefix == "fwd:" && lower.hasPrefix("fw:") {
            return trimmed
        }
        return "\(prefix) \(trimmed)"
    }

    private static func plainBodySource(for message: Message) -> String {
        if let plain = message.plainBody, !plain.isEmpty {
            return plain
        }
        if !message.snippet.isEmpty {
            return message.snippet
        }
        return ""
    }

    private static func quoteText(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.isEmpty ? ">" : "> \(line)" }
            .joined(separator: "\n")
    }

    private static let quoteDateFormatter = LockedQuoteDateFormatter()
}

private final class LockedQuoteDateFormatter: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: DateFormatter

    init() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        self.formatter = formatter
    }

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}
