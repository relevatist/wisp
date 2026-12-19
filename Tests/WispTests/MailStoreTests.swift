import Foundation
import Testing
@testable import WispCore

@Suite("GRDBMailStore")
struct MailStoreTests {
    private func makeAccount(
        id: UUID = UUID(),
        displayName: String = "Personal",
        email: String = "alice@example.com"
    ) -> Account {
        Account(
            id: id,
            displayName: displayName,
            email: email,
            imapHost: "imap.example.com",
            imapPort: 993,
            imapSecurity: .tls,
            smtpHost: "smtp.example.com",
            smtpPort: 465,
            smtpSecurity: .tls,
            username: email,
            appendToSent: true
        )
    }

    @Test
    func fileBackedStoreCreatesDatabaseAndRunsMigrations() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-tests-\(UUID().uuidString)", isDirectory: true)
        let dbURL = dir.appendingPathComponent("wisp.sqlite")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try GRDBMailStore(path: dbURL.path)
        let account = makeAccount()
        try await store.saveAccount(account)

        let reopened = try GRDBMailStore(path: dbURL.path)
        let accounts = try await reopened.fetchAccounts()
        #expect(accounts == [account])
    }

    @Test
    func accountUpdatePreservesChildrenAndDeleteCascades() async throws {
        let store = try GRDBMailStore.inMemory()
        var account = makeAccount()
        try await store.saveAccount(account)

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox, uidValidity: 10, lastSyncedUid: 5),
        ], accountId: account.id)
        let inbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        let inboxId = try #require(inbox.id)

        try await store.upsertMessages([
            Message(
                accountId: account.id,
                mailboxId: inboxId,
                uid: 1,
                from: "sender@example.com",
                to: account.email,
                subject: "Cascade check",
                date: Date(timeIntervalSince1970: 1_700_000_000),
                plainBody: "uniqueCascadeToken"
            ),
        ])
        _ = try await store.saveDraft(Draft(accountId: account.id, to: "bob@example.com", subject: "Draft"))

        // Updating account must not trigger ON DELETE CASCADE.
        account.displayName = "Updated Personal"
        account.appendToSent = false
        try await store.saveAccount(account)

        let fetchedAccount = try #require(try await store.fetchAccounts().first)
        #expect(fetchedAccount.displayName == "Updated Personal")
        #expect(fetchedAccount.appendToSent == false)
        #expect(try await store.fetchMailboxes(accountId: account.id).count == 1)
        #expect(try await store.search(query: "uniqueCascadeToken", accountId: nil).count == 1)

        // Deleting account cascades mailboxes, messages, drafts, and removes FTS entries.
        try await store.deleteAccount(id: account.id)
        #expect(try await store.fetchAccounts().isEmpty)
        #expect(try await store.fetchMailboxes(accountId: account.id).isEmpty)
        #expect(try await store.fetchDrafts(accountId: account.id).isEmpty)
        #expect(try await store.search(query: "uniqueCascadeToken", accountId: nil).isEmpty)
    }

    @Test
    func mailboxUpsertPreservesIdAndResetClearsCache() async throws {
        let store = try GRDBMailStore.inMemory()
        let account = makeAccount()
        try await store.saveAccount(account)

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox, uidValidity: 100, lastSyncedUid: 50, lowestSyncedUid: 10),
        ], accountId: account.id)
        let initial = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        let mailboxId = try #require(initial.id)

        try await store.upsertMessages([
            Message(
                accountId: account.id,
                mailboxId: mailboxId,
                uid: 50,
                from: "bob@example.com",
                to: account.email,
                subject: "Before reset",
                date: Date(timeIntervalSince1970: 1_700_000_100),
                plainBody: "resettableBodyToken"
            ),
        ])

        // Re-upserting mailbox with nil id must update in place and keep messages intact.
        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox, uidValidity: 100, lastSyncedUid: 60, lowestSyncedUid: 5),
        ], accountId: account.id)
        let updated = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        #expect(updated.id == mailboxId)
        #expect(updated.lastSyncedUid == 60)
        #expect(updated.lowestSyncedUid == 5)
        #expect(try await store.search(query: "resettableBodyToken", accountId: account.id).count == 1)

        // Resetting mailbox cache clears messages, FTS entries, and sync cursors.
        try await store.resetMailboxCache(mailboxId: mailboxId, uidValidity: 200)
        let reset = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        #expect(reset.uidValidity == 200)
        #expect(reset.lastSyncedUid == 0)
        #expect(reset.lowestSyncedUid == nil)
        #expect(try await store.search(query: "resettableBodyToken", accountId: account.id).isEmpty)
    }

    @Test
    func upsertMessagesPreservesCachedBodiesOnEnvelopeResync() async throws {
        let store = try GRDBMailStore.inMemory()
        let account = makeAccount()
        try await store.saveAccount(account)

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox),
        ], accountId: account.id)
        let inboxId = try #require(try await store.fetchMailboxes(accountId: account.id).first?.id)

        let envelope = Message(
            accountId: account.id,
            mailboxId: inboxId,
            uid: 42,
            messageIdHeader: "<msg-42@example.com>",
            from: "carol@example.com",
            to: account.email,
            subject: "Quarterly report",
            snippet: "See attached",
            date: Date(timeIntervalSince1970: 1_700_000_200),
            isRead: false,
            isStarred: false
        )
        try await store.upsertMessages([envelope])

        let saved = try #require(try await store.search(query: "Quarterly", accountId: account.id).first)
        let messageId = try #require(saved.id)

        try await store.saveBody(
            messageId: messageId,
            plain: "Full plain body with secretPhrase",
            html: "<p>Full HTML body</p>",
            attachments: [
                Attachment(messageId: messageId, partId: "2", filename: "report.pdf", mimeType: "application/pdf", sizeBytes: 1024),
            ]
        )

        let attachment = try #require(try await store.fetchAttachments(messageId: messageId).first)
        let attachmentId = try #require(attachment.id)
        try await store.updateAttachmentLocalPath(id: attachmentId, localPath: "/tmp/report.pdf")

        // Re-syncing envelope without bodies, snippet, or hasAttachments must keep cached values.
        var resynced = envelope
        resynced.snippet = ""
        resynced.hasAttachments = false
        resynced.isRead = true
        resynced.isStarred = true
        try await store.upsertMessages([resynced])

        let reloaded = try #require(try await store.fetchMessage(id: messageId))
        #expect(reloaded.isRead == true)
        #expect(reloaded.isStarred == true)
        #expect(reloaded.hasAttachments == true)
        #expect(reloaded.snippet == "See attached")
        #expect(reloaded.plainBody == "Full plain body with secretPhrase")
        #expect(reloaded.htmlBody == "<p>Full HTML body</p>")

        let reloadedAttachments = try await store.fetchAttachments(messageId: messageId)
        #expect(reloadedAttachments.count == 1)
        #expect(reloadedAttachments.first?.localPath == "/tmp/report.pdf")

        // Re-saving body preserves localPath for existing partId and removes stale attachments.
        try await store.saveBody(
            messageId: messageId,
            plain: "Updated plain body",
            html: "<p>Updated HTML</p>",
            attachments: [
                Attachment(messageId: messageId, partId: "2", filename: "report.pdf", mimeType: "application/pdf", sizeBytes: 1024),
                Attachment(messageId: messageId, partId: "3", filename: "notes.txt", mimeType: "text/plain", sizeBytes: 64),
            ]
        )
        let updatedAttachments = try await store.fetchAttachments(messageId: messageId)
        #expect(updatedAttachments.count == 2)
        #expect(updatedAttachments.first(where: { $0.partId == "2" })?.localPath == "/tmp/report.pdf")
        #expect(updatedAttachments.first(where: { $0.partId == "3" })?.localPath == nil)

        // Omitting a previously saved partId deletes the stale attachment row.
        try await store.saveBody(
            messageId: messageId,
            plain: "Updated plain body",
            html: "<p>Updated HTML</p>",
            attachments: [
                Attachment(messageId: messageId, partId: "2", filename: "report.pdf", mimeType: "application/pdf", sizeBytes: 1024),
            ]
        )
        let prunedAttachments = try await store.fetchAttachments(messageId: messageId)
        #expect(prunedAttachments.map(\.partId) == ["2"])
        #expect(prunedAttachments.first?.localPath == "/tmp/report.pdf")
    }

    @Test
    func flagsMoveAndDeleteMessageWorkAsExpected() async throws {
        let store = try GRDBMailStore.inMemory()
        let account = makeAccount()
        try await store.saveAccount(account)

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox),
            Mailbox(accountId: account.id, imapName: "Archive", role: .archive),
        ], accountId: account.id)
        let mailboxes = try await store.fetchMailboxes(accountId: account.id)
        let inboxId = try #require(mailboxes.first(where: { $0.role == .inbox })?.id)
        let archiveId = try #require(mailboxes.first(where: { $0.role == .archive })?.id)

        try await store.upsertMessages([
            Message(accountId: account.id, mailboxId: inboxId, uid: 10, from: "a@example.com", to: account.email, subject: "Movable", date: Date(timeIntervalSince1970: 1_700_000_300)),
            Message(accountId: account.id, mailboxId: archiveId, uid: 10, from: "b@example.com", to: account.email, subject: "Existing in archive", date: Date(timeIntervalSince1970: 1_700_000_250)),
        ])

        let movable = try #require(try await store.search(query: "Movable", accountId: account.id).first)
        let movableId = try #require(movable.id)

        try await store.updateMessageFlags(id: movableId, isRead: true, isStarred: nil)
        var fetched = try #require(try await store.fetchMessage(id: movableId))
        #expect(fetched.isRead == true)
        #expect(fetched.isStarred == false)

        try await store.updateMessageFlags(id: movableId, isRead: nil, isStarred: true)
        fetched = try #require(try await store.fetchMessage(id: movableId))
        #expect(fetched.isRead == true)
        #expect(fetched.isStarred == true)

        // Optimistic move with nil newUid resolves UID collision safely without wrapping to 0.
        try await store.moveMessage(id: movableId, toMailboxId: archiveId)
        fetched = try #require(try await store.fetchMessage(id: movableId))
        #expect(fetched.mailboxId == archiveId)
        #expect(fetched.uid != 10)
        #expect(fetched.uid > 0)

        // Move with explicit newUid reconciles an existing duplicate row at (toMailboxId, newUid).
        try await store.saveBody(messageId: movableId, plain: "Cached body on moved row", html: nil, attachments: [])
        try await store.moveMessage(id: movableId, toMailboxId: archiveId, newUid: 10)
        fetched = try #require(try await store.fetchMessage(id: movableId))
        #expect(fetched.mailboxId == archiveId)
        #expect(fetched.uid == 10)
        #expect(fetched.plainBody == "Cached body on moved row")

        try await store.deleteMessage(id: movableId)
        #expect(try await store.fetchMessage(id: movableId) == nil)
        #expect(try await store.search(query: "Movable", accountId: account.id).isEmpty)
    }

    @Test
    func fts5SearchMatchesSenderSubjectBodyAndHandlesSpecialCharacters() async throws {
        let store = try GRDBMailStore.inMemory()
        let accountA = makeAccount(displayName: "Work", email: "work@example.com")
        let accountB = makeAccount(displayName: "Home", email: "home@example.com")
        try await store.saveAccount(accountA)
        try await store.saveAccount(accountB)

        try await store.upsertMailboxes([
            Mailbox(accountId: accountA.id, imapName: "INBOX", role: .inbox),
        ], accountId: accountA.id)
        try await store.upsertMailboxes([
            Mailbox(accountId: accountB.id, imapName: "INBOX", role: .inbox),
        ], accountId: accountB.id)

        let inboxA = try #require(try await store.fetchMailboxes(accountId: accountA.id).first?.id)
        let inboxB = try #require(try await store.fetchMailboxes(accountId: accountB.id).first?.id)

        try await store.upsertMessages([
            Message(
                accountId: accountA.id,
                mailboxId: inboxA,
                uid: 1,
                from: "Elena Rostova <elena@acme.test>",
                to: accountA.email,
                subject: "Roadmap review",
                date: Date(timeIntervalSince1970: 1_700_000_500)
            ),
            Message(
                accountId: accountB.id,
                mailboxId: inboxB,
                uid: 1,
                from: "Marcus <marcus@friends.test>",
                to: accountB.email,
                subject: "Weekend hike",
                date: Date(timeIntervalSince1970: 1_700_000_600)
            ),
        ])

        let workMsg = try #require(try await store.search(query: "Roadmap", accountId: accountA.id).first)
        let workMsgId = try #require(workMsg.id)
        try await store.saveBody(
            messageId: workMsgId,
            plain: "Let us finalize the zephyr architecture before Friday.",
            html: nil,
            attachments: []
        )

        // Match by sender
        let bySender = try await store.search(query: "elena", accountId: nil)
        #expect(bySender.map(\.subject) == ["Roadmap review"])

        // Match by subject
        let bySubject = try await store.search(query: "Weekend", accountId: nil)
        #expect(bySubject.map(\.subject) == ["Weekend hike"])

        // Match by plainBody updated via saveBody
        let byBody = try await store.search(query: "zephyr", accountId: nil)
        #expect(byBody.map(\.id) == [workMsgId])

        // Filter by accountId
        #expect(try await store.search(query: "zephyr", accountId: accountA.id).count == 1)
        #expect(try await store.search(query: "zephyr", accountId: accountB.id).isEmpty)

        // Blank and punctuation-only / operator-heavy queries must not throw.
        #expect(try await store.search(query: "   ", accountId: nil).isEmpty)
        #expect(try await store.search(query: "\"\"***():--!", accountId: nil).isEmpty)
        #expect(try await store.search(query: "\"quoted\" OR NOT *", accountId: nil).isEmpty)

        let sanitized = try await store.search(query: "\"roadmap\" (elena): *", accountId: nil)
        #expect(sanitized.map(\.id) == [workMsgId])
    }

    @Test
    func draftCrudPersistsAttachmentPaths() async throws {
        let store = try GRDBMailStore.inMemory()
        let account = makeAccount()
        try await store.saveAccount(account)

        let draft = Draft(
            accountId: account.id,
            to: "dest@example.com",
            cc: "cc@example.com",
            bcc: "bcc@example.com",
            subject: "Hello",
            plainBody: "Body text",
            attachmentPaths: ["/tmp/a.txt", "/tmp/b.pdf"],
            inReplyTo: "<orig@example.com>",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_700)
        )

        let saved = try await store.saveDraft(draft)
        let draftId = try #require(saved.id)

        var fetched = try await store.fetchDrafts(accountId: account.id)
        #expect(fetched.count == 1)
        #expect(fetched.first?.attachmentPaths == ["/tmp/a.txt", "/tmp/b.pdf"])

        var updatedDraft = saved
        updatedDraft.subject = "Hello updated"
        updatedDraft.attachmentPaths = ["/tmp/c.png"]
        _ = try await store.saveDraft(updatedDraft)

        fetched = try await store.fetchDrafts(accountId: account.id)
        #expect(fetched.count == 1)
        #expect(fetched.first?.id == draftId)
        #expect(fetched.first?.subject == "Hello updated")
        #expect(fetched.first?.attachmentPaths == ["/tmp/c.png"])

        try await store.deleteDraft(id: draftId)
        #expect(try await store.fetchDrafts(accountId: account.id).isEmpty)
    }

    @Test
    func observeMessagesEmitsUpdatesForScopes() async throws {
        let store = try GRDBMailStore.inMemory()
        let accountA = makeAccount(displayName: "A", email: "a@example.com")
        let accountB = makeAccount(displayName: "B", email: "b@example.com")
        try await store.saveAccount(accountA)
        try await store.saveAccount(accountB)

        try await store.upsertMailboxes([
            Mailbox(accountId: accountA.id, imapName: "INBOX", role: .inbox),
            Mailbox(accountId: accountA.id, imapName: "Archive", role: .archive),
        ], accountId: accountA.id)
        try await store.upsertMailboxes([
            Mailbox(accountId: accountB.id, imapName: "INBOX", role: .inbox),
        ], accountId: accountB.id)

        let mailboxesA = try await store.fetchMailboxes(accountId: accountA.id)
        let inboxA = try #require(mailboxesA.first(where: { $0.role == .inbox })?.id)
        let archiveA = try #require(mailboxesA.first(where: { $0.role == .archive })?.id)
        let inboxB = try #require(try await store.fetchMailboxes(accountId: accountB.id).first?.id)

        var unifiedIterator = store.observeMessages(scope: .unifiedInbox).makeAsyncIterator()
        let initialUnified = try await unifiedIterator.next()
        #expect(initialUnified == [])

        // Insert one message in Inbox A, one in Archive A, one in Inbox B.
        try await store.upsertMessages([
            Message(accountId: accountA.id, mailboxId: inboxA, uid: 1, from: "x@example.com", to: accountA.email, subject: "Inbox A", date: Date(timeIntervalSince1970: 1_700_001_000)),
            Message(accountId: accountA.id, mailboxId: archiveA, uid: 1, from: "y@example.com", to: accountA.email, subject: "Archive A", date: Date(timeIntervalSince1970: 1_700_001_100)),
            Message(accountId: accountB.id, mailboxId: inboxB, uid: 1, from: "z@example.com", to: accountB.email, subject: "Inbox B", date: Date(timeIntervalSince1970: 1_700_001_200)),
        ])

        let nextUnified = try await unifiedIterator.next()
        #expect(nextUnified?.map(\.subject) == ["Inbox B", "Inbox A"])

        // Verify .accountInbox and .mailbox scopes.
        var accountInboxIterator = store.observeMessages(scope: .accountInbox(accountA.id)).makeAsyncIterator()
        let accountInboxMessages = try await accountInboxIterator.next()
        #expect(accountInboxMessages?.map(\.subject) == ["Inbox A"])

        var archiveIterator = store.observeMessages(scope: .mailbox(archiveA)).makeAsyncIterator()
        let archiveMessages = try await archiveIterator.next()
        #expect(archiveMessages?.map(\.subject) == ["Archive A"])
    }

    @Test
    func observeAccountsAndMailboxesEmitUpdates() async throws {
        let store = try GRDBMailStore.inMemory()
        var accountIterator = store.observeAccounts().makeAsyncIterator()
        #expect(try await accountIterator.next() == [])

        let account = makeAccount(displayName: "Work", email: "work@example.com")
        try await store.saveAccount(account)
        #expect(try await accountIterator.next() == [account])

        var mailboxIterator = store.observeMailboxes(accountId: account.id).makeAsyncIterator()
        #expect(try await mailboxIterator.next() == [])

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox),
        ], accountId: account.id)
        let observedMailboxes = try await mailboxIterator.next()
        #expect(observedMailboxes?.map(\.imapName) == ["INBOX"])
    }
}
