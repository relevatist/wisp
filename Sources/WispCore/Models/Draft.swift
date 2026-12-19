import Foundation

public struct Draft: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: Int64?
    public var accountId: UUID
    public var to: String
    public var cc: String?
    public var bcc: String?
    public var subject: String
    public var plainBody: String
    public var attachmentPaths: [String]
    public var inReplyTo: String?
    public var updatedAt: Date

    public init(
        id: Int64? = nil,
        accountId: UUID,
        to: String = "",
        cc: String? = nil,
        bcc: String? = nil,
        subject: String = "",
        plainBody: String = "",
        attachmentPaths: [String] = [],
        inReplyTo: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.accountId = accountId
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.plainBody = plainBody
        self.attachmentPaths = attachmentPaths
        self.inReplyTo = inReplyTo
        self.updatedAt = updatedAt
    }
}
