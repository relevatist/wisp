#if DEBUG
import Foundation

public enum DemoFixtureError: Error, LocalizedError, Sendable, Equatable {
    case networkDisabled

    public var errorDescription: String? {
        switch self {
        case .networkDisabled:
            return "Network access is disabled in demo mode."
        }
    }
}

public enum DemoFixture {
    public struct SeedResult: Sendable {
        public let accounts: [Account]
        public let mailboxes: [Mailbox]
        public let inboxMessages: [Message]
        public let selectedMessageId: Int64?

        public init(
            accounts: [Account],
            mailboxes: [Mailbox],
            inboxMessages: [Message],
            selectedMessageId: Int64?
        ) {
            self.accounts = accounts
            self.mailboxes = mailboxes
            self.inboxMessages = inboxMessages
            self.selectedMessageId = selectedMessageId
        }
    }

    public static let disabledIMAPClientFactory: IMAPClientFactory = { _ in
        DemoDisabledIMAPClient()
    }

    public static let disabledSMTPClientFactory: SMTPClientFactory = { _ in
        DemoDisabledSMTPClient()
    }

    private static let personalAccountId = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private static let workAccountId = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!

    public static func seed(
        into mailStore: any MailStore,
        secretStore: any SecretStore,
        now: Date = Date()
    ) async throws -> SeedResult {
        let personalAccount = Account(
            id: personalAccountId,
            displayName: "Personal",
            email: "maya@example.org",
            imapHost: "imap.example.org",
            imapPort: 993,
            imapSecurity: .tls,
            smtpHost: "smtp.example.org",
            smtpPort: 465,
            smtpSecurity: .tls,
            username: "maya@example.org",
            appendToSent: true
        )
        let workAccount = Account(
            id: workAccountId,
            displayName: "Work",
            email: "maya.chen@example.com",
            imapHost: "imap.example.com",
            imapPort: 993,
            imapSecurity: .tls,
            smtpHost: "smtp.example.com",
            smtpPort: 465,
            smtpSecurity: .tls,
            username: "maya.chen@example.com",
            appendToSent: true
        )

        let accounts = [personalAccount, workAccount]
        for account in accounts {
            try await mailStore.saveAccount(account)
            try await secretStore.savePassword("demo-password-not-real", forAccountId: account.id)
            try await mailStore.upsertMailboxes(standardMailboxes(for: account.id), accountId: account.id)
        }

        let personalMailboxes = try await mailStore.fetchMailboxes(accountId: personalAccount.id)
        let workMailboxes = try await mailStore.fetchMailboxes(accountId: workAccount.id)
        let allMailboxes = personalMailboxes + workMailboxes

        func mailboxId(_ accountId: UUID, _ role: MailboxRole) -> Int64 {
            let candidates = accountId == personalAccount.id ? personalMailboxes : workMailboxes
            guard let id = candidates.first(where: { $0.role == role })?.id else {
                preconditionFailure("Missing seeded \(role.rawValue) mailbox for \(accountId)")
            }
            return id
        }

        let personalInboxId = mailboxId(personalAccount.id, .inbox)
        let personalSentId = mailboxId(personalAccount.id, .sent)
        let personalArchiveId = mailboxId(personalAccount.id, .archive)
        let personalTrashId = mailboxId(personalAccount.id, .trash)

        let workInboxId = mailboxId(workAccount.id, .inbox)
        let workSentId = mailboxId(workAccount.id, .sent)
        let workArchiveId = mailboxId(workAccount.id, .archive)

        let selectedSubject = "Notes from the Tuesday design review"

        let inboxSeedMessages: [Message] = [
            Message(
                accountId: workAccount.id,
                mailboxId: workInboxId,
                uid: 101,
                messageIdHeader: "<demo-101@example.com>",
                from: "David Park <david.park@example.com>",
                to: "maya.chen@example.com",
                subject: "Keyboard shortcut audit for v0.2",
                snippet: "I walked through the cheatsheet and noted two minor gaps in folder navigation.",
                date: now.addingTimeInterval(-18 * 60),
                isRead: false,
                isStarred: false,
                plainBody: """
                Hi Maya,

                I walked through the cheatsheet and noted two minor gaps in folder navigation. Everything else felt consistent and predictable.

                1. Add a quick binding to jump directly to Archive without opening the move sheet.
                2. Confirm Escape clears search focus before closing any parent panel.

                Let me know if you want to pair on those changes Thursday morning.

                David
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalInboxId,
                uid: 201,
                messageIdHeader: "<demo-201@example.org>",
                from: "Hannah Sato <hannah@example.org>",
                to: "maya@example.org",
                subject: "Saturday morning trail run",
                snippet: "Still on for 7:30 at the north trailhead. Weather looks clear and cool.",
                date: now.addingTimeInterval(-2 * 3600),
                isRead: false,
                isStarred: true,
                plainBody: """
                Hi Maya,

                Still on for 7:30 at the north trailhead. Weather looks clear and cool, around 54 degrees at the start.

                I will bring extra water in case we take the ridge loop back. There is a bakery open near the parking lot if you want coffee afterward.

                Hannah
                """
            ),
            Message(
                accountId: workAccount.id,
                mailboxId: workInboxId,
                uid: 102,
                messageIdHeader: "<demo-102@example.com>",
                from: "Clara Lind <clara.lind@example.com>",
                to: "maya.chen@example.com",
                cc: "product-team@example.com",
                subject: selectedSubject,
                snippet: "Here is the short summary from Tuesday along with the next steps we agreed on.",
                date: now.addingTimeInterval(-5 * 3600),
                isRead: true,
                isStarred: true,
                plainBody: """
                Hi Maya,

                Here is the short summary from Tuesday along with the next steps we agreed on.

                What stayed the same:
                - Three-pane layout with quiet typography and generous spacing.
                - Single unread dot in the message list, no badge counts in the sidebar or Dock.
                - Remote images, external stylesheets, and tracking pixels remain blocked until explicitly requested.

                What we decided to refine:
                - Keep the peripheral status bar to a single calm line at the bottom of the window.
                - Surface sync errors inline in a popover so reading is never interrupted by modal dialogs.
                - Document default bindings alongside sparse overrides in keybindings.json.

                If this matches your notes, I will update the reference doc before Friday.

                Best,
                Clara
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalInboxId,
                uid: 202,
                messageIdHeader: "<demo-202@example.org>",
                from: "Oakridge Library <notices@example.org>",
                to: "maya@example.org",
                subject: "Hold ready for pickup",
                snippet: "The Elements of Typographic Style is available at the front desk until Tuesday.",
                date: now.addingTimeInterval(-26 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hello Maya,

                Your requested item is ready for pickup at the Main Branch front desk:

                Title: The Elements of Typographic Style
                Author: Robert Bringhurst
                Hold expires: Tuesday at 6:00 PM

                No action is needed if you no longer want this item. It will return to the shelf automatically.

                Oakridge Library
                """
            ),
            Message(
                accountId: workAccount.id,
                mailboxId: workInboxId,
                uid: 103,
                messageIdHeader: "<demo-103@example.com>",
                from: "Owen Patel <owen.patel@example.com>",
                to: "maya.chen@example.com",
                subject: "IMAP connection timeout check",
                snippet: "Reproduced the wake-from-sleep reconnect path on macOS 15 with TLS.",
                date: now.addingTimeInterval(-49 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hi Maya,

                I reproduced the wake-from-sleep reconnect path on macOS 15 with TLS. The read idle timeout tears down the stale socket cleanly, and the next manual refresh opens a fresh connection in under a second.

                I will leave the polling interval at five minutes since that keeps background traffic minimal.

                Owen
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalInboxId,
                uid: 203,
                messageIdHeader: "<demo-203@example.org>",
                from: "Samir Haddad <samir@example.org>",
                to: "maya@example.org",
                subject: "Sourdough starter notes",
                snippet: "Feeding at 1:2:2 with rye flour kept the levain steady through the week.",
                date: now.addingTimeInterval(-78 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hi Maya,

                Feeding at 1:2:2 with rye flour kept the levain steady through the week. Keeping it on the cooler counter overnight gave a better crust without over-proofing.

                Let me know how the weekend loaf turns out.

                Samir
                """
            ),
            Message(
                accountId: workAccount.id,
                mailboxId: workInboxId,
                uid: 104,
                messageIdHeader: "<demo-104@example.com>",
                from: "Release Dispatch <builds@example.com>",
                to: "maya.chen@example.com",
                subject: "Weekly dependency summary",
                snippet: "No security advisories across five SwiftPM dependencies this week.",
                date: now.addingTimeInterval(-120 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Weekly dependency summary

                All five SwiftPM packages resolved cleanly from Package.resolved with no security advisories reported.

                - swift-nio
                - swift-nio-ssl
                - swift-nio-imap
                - swift-nio-transport-services
                - GRDB.swift

                No updates required this week.
                """
            ),
        ]

        let otherMessages: [Message] = [
            Message(
                accountId: workAccount.id,
                mailboxId: workSentId,
                uid: 301,
                messageIdHeader: "<demo-301@example.com>",
                from: "Maya Chen <maya.chen@example.com>",
                to: "clara.lind@example.com",
                subject: "Re: Agenda for Tuesday review",
                snippet: "Added privacy banner spacing and keymap override docs to the agenda.",
                date: now.addingTimeInterval(-30 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hi Clara,

                Added privacy banner spacing and keymap override docs to the agenda. See you Tuesday.

                Maya
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalSentId,
                uid: 302,
                messageIdHeader: "<demo-302@example.org>",
                from: "Maya Chen <maya@example.org>",
                to: "hannah@example.org",
                subject: "Re: Weekend book swap",
                snippet: "I set aside both paperbacks by the door for whenever you swing by.",
                date: now.addingTimeInterval(-96 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hi Hannah,

                I set aside both paperbacks by the door for whenever you swing by.

                Maya
                """
            ),
            Message(
                accountId: workAccount.id,
                mailboxId: workArchiveId,
                uid: 401,
                messageIdHeader: "<demo-401@example.com>",
                from: "Nora Bell <nora.bell@example.com>",
                to: "maya.chen@example.com",
                subject: "Q1 accessibility checklist",
                snippet: "All keyboard focus rings and VoiceOver labels passed review.",
                date: now.addingTimeInterval(-240 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Hi Maya,

                All keyboard focus rings and VoiceOver labels passed review. Archiving this thread for reference.

                Nora
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalArchiveId,
                uid: 402,
                messageIdHeader: "<demo-402@example.org>",
                from: "Cedar Bike Shop <service@example.org>",
                to: "maya@example.org",
                subject: "Tune-up receipt",
                snippet: "Your bicycle tune-up is complete and paid in full.",
                date: now.addingTimeInterval(-310 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: """
                Thank you for visiting Cedar Bike Shop.

                Service: Annual tune-up and brake cable adjustment
                Status: Paid

                Ride safely.
                """
            ),
            Message(
                accountId: personalAccount.id,
                mailboxId: personalTrashId,
                uid: 501,
                messageIdHeader: "<demo-501@example.org>",
                from: "Storefront Updates <news@example.org>",
                to: "maya@example.org",
                subject: "Seasonal catalog notice",
                snippet: "Our spring catalog is now available online.",
                date: now.addingTimeInterval(-190 * 3600),
                isRead: true,
                isStarred: false,
                plainBody: "Our spring catalog is now available online."
            ),
        ]

        try await mailStore.upsertMessages(inboxSeedMessages + otherMessages)

        let storedInboxMessages = try await loadUnifiedInboxMessages(from: mailStore)
        let selectedMessageId = storedInboxMessages.first(where: { $0.subject == selectedSubject })?.id
            ?? storedInboxMessages.first?.id

        return SeedResult(
            accounts: accounts,
            mailboxes: allMailboxes,
            inboxMessages: storedInboxMessages,
            selectedMessageId: selectedMessageId
        )
    }

    private static func standardMailboxes(for accountId: UUID) -> [Mailbox] {
        [
            Mailbox(accountId: accountId, imapName: "INBOX", role: .inbox, uidValidity: 1, lastSyncedUid: 203),
            Mailbox(accountId: accountId, imapName: "Sent", role: .sent, uidValidity: 2, lastSyncedUid: 302),
            Mailbox(accountId: accountId, imapName: "Archive", role: .archive, uidValidity: 3, lastSyncedUid: 402),
            Mailbox(accountId: accountId, imapName: "Trash", role: .trash, uidValidity: 4, lastSyncedUid: 501),
        ]
    }

    private static func loadUnifiedInboxMessages(from mailStore: any MailStore) async throws -> [Message] {
        for try await messages in mailStore.observeMessages(scope: .unifiedInbox) {
            return messages
        }
        return []
    }
}

private struct DemoDisabledIMAPClient: IMAPClient {
    func verifyConnection() async throws {
        throw DemoFixtureError.networkDisabled
    }

    func disconnect() async {}

    func listMailboxes() async throws -> [RemoteMailbox] {
        throw DemoFixtureError.networkDisabled
    }

    func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        throw DemoFixtureError.networkDisabled
    }

    func fetchEnvelopes(
        mailbox: String,
        uidRange: ClosedRange<UInt32>
    ) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) {
        throw DemoFixtureError.networkDisabled
    }

    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        throw DemoFixtureError.networkDisabled
    }

    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        throw DemoFixtureError.networkDisabled
    }

    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {
        throw DemoFixtureError.networkDisabled
    }

    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {
        throw DemoFixtureError.networkDisabled
    }

    func delete(mailbox: String, uids: [UInt32]) async throws {
        throw DemoFixtureError.networkDisabled
    }

    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {
        throw DemoFixtureError.networkDisabled
    }
}

private struct DemoDisabledSMTPClient: SMTPClient {
    func send(_ message: OutgoingMIMEMessage) async throws {
        throw DemoFixtureError.networkDisabled
    }

    func verifyConnection() async throws {
        throw DemoFixtureError.networkDisabled
    }
}
#endif
