import Foundation

public enum MailboxRole: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case inbox
    case sent
    case archive
    case trash
    case drafts
    case junk
    case custom

    public var sortOrder: Int {
        switch self {
        case .inbox: return 0
        case .sent: return 1
        case .drafts: return 2
        case .archive: return 3
        case .trash: return 4
        case .junk: return 5
        case .custom: return 6
        }
    }
}

public struct Mailbox: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: Int64?
    public var accountId: UUID
    public var imapName: String
    public var role: MailboxRole
    public var uidValidity: UInt32?
    public var lastSyncedUid: UInt32
    public var lowestSyncedUid: UInt32?

    public init(
        id: Int64? = nil,
        accountId: UUID,
        imapName: String,
        role: MailboxRole = .custom,
        uidValidity: UInt32? = nil,
        lastSyncedUid: UInt32 = 0,
        lowestSyncedUid: UInt32? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.imapName = imapName
        self.role = role
        self.uidValidity = uidValidity
        self.lastSyncedUid = lastSyncedUid
        self.lowestSyncedUid = lowestSyncedUid
    }

    public static func sortedByPriority(_ mailboxes: [Mailbox]) -> [Mailbox] {
        mailboxes.sorted { lhs, rhs in
            if lhs.role.sortOrder != rhs.role.sortOrder {
                return lhs.role.sortOrder < rhs.role.sortOrder
            }
            return lhs.imapName.localizedCaseInsensitiveCompare(rhs.imapName) == .orderedAscending
        }
    }
}

public enum MailboxScope: Sendable, Equatable, Hashable {
    case unifiedInbox
    case mailbox(Int64)
    case accountInbox(UUID)
}
