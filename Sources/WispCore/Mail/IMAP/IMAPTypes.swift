import Foundation

public struct RemoteMailbox: Sendable, Equatable, Hashable {
    public var imapName: String
    public var delimiter: String?
    public var attributes: [String]
    public var role: MailboxRole

    public init(
        imapName: String,
        delimiter: String? = nil,
        attributes: [String] = [],
        role: MailboxRole? = nil
    ) {
        self.imapName = imapName
        self.delimiter = delimiter
        self.attributes = attributes
        self.role = role ?? Self.resolveRole(imapName: imapName, attributes: attributes)
    }

    public static func resolveRole(imapName: String, attributes: [String]) -> MailboxRole {
        if imapName.caseInsensitiveCompare("INBOX") == .orderedSame {
            return .inbox
        }

        let lowerAttrs = Set(attributes.map { $0.lowercased() })
        if lowerAttrs.contains("\\sent") { return .sent }
        if lowerAttrs.contains("\\archive") || lowerAttrs.contains("\\all") { return .archive }
        if lowerAttrs.contains("\\trash") { return .trash }
        if lowerAttrs.contains("\\drafts") { return .drafts }
        if lowerAttrs.contains("\\junk") { return .junk }

        let leafName = imapName
            .split(whereSeparator: { $0 == "/" || $0 == "." })
            .last
            .map(String.init)?
            .lowercased() ?? imapName.lowercased()

        switch leafName {
        case "inbox":
            return .inbox
        case "sent", "sent items", "sent messages", "sent mail":
            return .sent
        case "archive", "archives", "all mail":
            return .archive
        case "trash", "deleted", "deleted items", "deleted messages", "bin":
            return .trash
        case "draft", "drafts":
            return .drafts
        case "junk", "spam", "junk e-mail", "junk email", "bulk mail":
            return .junk
        default:
            return .custom
        }
    }
}

public struct MailboxStatus: Sendable, Equatable, Hashable {
    public var uidValidity: UInt32
    public var uidNext: UInt32
    public var messageCount: Int
    public var unseenCount: Int

    public init(
        uidValidity: UInt32,
        uidNext: UInt32,
        messageCount: Int,
        unseenCount: Int
    ) {
        self.uidValidity = uidValidity
        self.uidNext = uidNext
        self.messageCount = messageCount
        self.unseenCount = unseenCount
    }
}

public struct MessageFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let seen = MessageFlags(rawValue: 1 << 0)
    public static let flagged = MessageFlags(rawValue: 1 << 1)
    public static let answered = MessageFlags(rawValue: 1 << 2)
    public static let deleted = MessageFlags(rawValue: 1 << 3)
    public static let draft = MessageFlags(rawValue: 1 << 4)
}

public struct RemoteEnvelope: Sendable, Equatable, Hashable {
    public var uid: UInt32
    public var messageIdHeader: String?
    public var from: String
    public var to: String
    public var cc: String?
    public var subject: String
    public var date: Date
    public var flags: MessageFlags
    public var hasAttachments: Bool

    public init(
        uid: UInt32,
        messageIdHeader: String? = nil,
        from: String,
        to: String,
        cc: String? = nil,
        subject: String,
        date: Date,
        flags: MessageFlags = [],
        hasAttachments: Bool = false
    ) {
        self.uid = uid
        self.messageIdHeader = messageIdHeader
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.date = date
        self.flags = flags
        self.hasAttachments = hasAttachments
    }
}

public struct IMAPAccountConfig: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var security: ConnectionSecurity
    public var username: String
    public var password: String

    public init(
        host: String,
        port: Int = 993,
        security: ConnectionSecurity = .tls,
        username: String,
        password: String
    ) {
        self.host = host
        self.port = port
        self.security = security
        self.username = username
        self.password = password
    }

    public init(account: Account, password: String) {
        self.init(
            host: account.imapHost,
            port: account.imapPort,
            security: account.imapSecurity,
            username: account.username,
            password: password
        )
    }
}

public enum IMAPError: Error, Sendable, Equatable, LocalizedError {
    case connectionFailed(String)
    case tlsUpgradeFailed(String)
    case authenticationFailed(String)
    case commandFailed(command: String, status: String, message: String)
    case invalidResponse(String)
    case messageNotFound(uid: UInt32)
    case attachmentNotFound(uid: UInt32, partId: String)
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason):
            return "IMAP connection failed: \(reason)"
        case .tlsUpgradeFailed(let reason):
            return "IMAP STARTTLS upgrade failed: \(reason)"
        case .authenticationFailed(let reason):
            return "IMAP authentication failed: \(reason)"
        case .commandFailed(let command, let status, let message):
            return "IMAP \(command) failed (\(status)): \(message)"
        case .invalidResponse(let reason):
            return "Invalid IMAP response: \(reason)"
        case .messageNotFound(let uid):
            return "IMAP message UID \(uid) not found"
        case .attachmentNotFound(let uid, let partId):
            return "IMAP attachment part \(partId) not found for UID \(uid)"
        case .disconnected:
            return "IMAP connection closed unexpectedly"
        }
    }
}
