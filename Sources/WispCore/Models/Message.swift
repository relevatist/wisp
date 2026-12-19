import Foundation

public struct Message: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: Int64?
    public var accountId: UUID
    public var mailboxId: Int64
    public var uid: UInt32
    public var messageIdHeader: String?
    public var from: String
    public var to: String
    public var cc: String?
    public var subject: String
    public var snippet: String
    public var date: Date
    public var isRead: Bool
    public var isStarred: Bool
    public var hasAttachments: Bool
    public var plainBody: String?
    public var htmlBody: String?

    public init(
        id: Int64? = nil,
        accountId: UUID,
        mailboxId: Int64,
        uid: UInt32,
        messageIdHeader: String? = nil,
        from: String,
        to: String,
        cc: String? = nil,
        subject: String,
        snippet: String = "",
        date: Date,
        isRead: Bool = false,
        isStarred: Bool = false,
        hasAttachments: Bool = false,
        plainBody: String? = nil,
        htmlBody: String? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.mailboxId = mailboxId
        self.uid = uid
        self.messageIdHeader = messageIdHeader
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.snippet = snippet
        self.date = date
        self.isRead = isRead
        self.isStarred = isStarred
        self.hasAttachments = hasAttachments
        self.plainBody = plainBody
        self.htmlBody = htmlBody
    }
}
