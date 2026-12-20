import Foundation
import Testing
@testable import WispCore

private actor ComposeMockIMAPClient: IMAPClient {
    struct AppendRecord: Sendable, Equatable {
        let mailbox: String
        let rawMessage: Data
        let flags: MessageFlags
    }

    private(set) var appends: [AppendRecord] = []
    var appendError: (any Error)?

    func setAppendError(_ error: (any Error)?) {
        appendError = error
    }

    func listMailboxes() async throws -> [RemoteMailbox] { [] }
    func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        MailboxStatus(uidValidity: 1, uidNext: 1, messageCount: 0, unseenCount: 0)
    }
    func fetchEnvelopes(
        mailbox: String,
        uidRange: ClosedRange<UInt32>
    ) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) { (1, []) }
    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        ParsedBody(plain: nil, html: nil, attachments: [])
    }
    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data { Data() }
    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {}
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {}
    func delete(mailbox: String, uids: [UInt32]) async throws {}

    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {
        if let appendError {
            throw appendError
        }
        appends.append(AppendRecord(mailbox: mailbox, rawMessage: rawMessage, flags: flags))
    }
}

private actor ComposeMockSMTPClient: SMTPClient {
    private(set) var sentMessages: [OutgoingMIMEMessage] = []
    var sendError: (any Error)?

    func setSendError(_ error: (any Error)?) {
        sendError = error
    }

    func send(_ message: OutgoingMIMEMessage) async throws {
        if let sendError {
            throw sendError
        }
        sentMessages.append(message)
    }

    func verifyConnection() async throws {}
}

@Suite("ComposeService")
struct ComposeServiceTests {
    private struct Fixture {
        let store: GRDBMailStore
        let imapClient: ComposeMockIMAPClient
        let smtpClient: ComposeMockSMTPClient
        let service: ComposeService
        let account: Account
    }

    private func makeFixture(appendToSent: Bool = true) async throws -> Fixture {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()

        let account = Account(
            displayName: "Alice",
            email: "alice@example.com",
            imapHost: "imap.example.com",
            smtpHost: "smtp.example.com",
            username: "alice@example.com",
            appendToSent: appendToSent
        )
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        try await store.upsertMailboxes(
            [
                Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox),
                Mailbox(accountId: account.id, imapName: "Sent", role: .sent),
            ],
            accountId: account.id
        )

        let imapClient = ComposeMockIMAPClient()
        let smtpClient = ComposeMockSMTPClient()
        let syncEngine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in imapClient }
        )
        let service = ComposeService(
            mailStore: store,
            secretStore: secrets,
            syncEngine: syncEngine,
            smtpClientFactory: { _ in smtpClient }
        )

        return Fixture(
            store: store,
            imapClient: imapClient,
            smtpClient: smtpClient,
            service: service,
            account: account
        )
    }

    @Test("Builds single reply draft with Re: prefix, In-Reply-To, and quoted plain text")
    func buildsSingleReplyDraft() async throws {
        let f = try await makeFixture()
        let original = Message(
            accountId: f.account.id,
            mailboxId: 1,
            uid: 10,
            messageIdHeader: "<orig-10@example.com>",
            from: "Bob <bob@example.com>",
            to: "Alice <alice@example.com>, Carol <carol@example.com>",
            cc: "Dave <dave@example.com>",
            subject: "Project Update",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            plainBody: "Line one\n\nLine two"
        )

        let draft = f.service.replyDraft(to: original, account: f.account, replyAll: false)
        #expect(draft.accountId == f.account.id)
        #expect(draft.to == "Bob <bob@example.com>")
        #expect(draft.cc == nil)
        #expect(draft.subject == "Re: Project Update")
        #expect(draft.inReplyTo == "<orig-10@example.com>")
        #expect(draft.plainBody.contains("> Line one"))
        #expect(draft.plainBody.contains(">\n> Line two"))

        // Does not duplicate Re: prefix
        var alreadyReplied = original
        alreadyReplied.subject = "Re: Project Update"
        let secondDraft = f.service.replyDraft(to: alreadyReplied, account: f.account, replyAll: false)
        #expect(secondDraft.subject == "Re: Project Update")
    }

    @Test("Builds reply-all draft excluding own email address and deduplicating recipients")
    func buildsReplyAllDraftExcludingSelf() async throws {
        let f = try await makeFixture()
        let original = Message(
            accountId: f.account.id,
            mailboxId: 1,
            uid: 11,
            messageIdHeader: "<orig-11@example.com>",
            from: "Bob <bob@example.com>",
            to: "ALICE@EXAMPLE.COM, Carol <carol@example.com>",
            cc: "bob@example.com, Dave <dave@example.com>, carol@example.com",
            subject: "Sync",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            plainBody: "Meeting at 3pm"
        )

        let draft = f.service.replyDraft(to: original, account: f.account, replyAll: true)
        #expect(draft.to == "Bob <bob@example.com>")
        #expect(draft.cc == "Carol <carol@example.com>, Dave <dave@example.com>")
        #expect(draft.cc?.lowercased().contains("alice@example.com") == false)
    }

    @Test("Builds forward draft with Fwd: prefix and forwarded header block")
    func buildsForwardDraft() async throws {
        let f = try await makeFixture()
        let original = Message(
            accountId: f.account.id,
            mailboxId: 1,
            uid: 12,
            messageIdHeader: "<orig-12@example.com>",
            from: "Bob <bob@example.com>",
            to: "alice@example.com",
            cc: "carol@example.com",
            subject: "Quarterly Plan",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            plainBody: "See details below."
        )

        let draft = f.service.forwardDraft(of: original, account: f.account)
        #expect(draft.to == "")
        #expect(draft.cc == nil)
        #expect(draft.inReplyTo == nil)
        #expect(draft.subject == "Fwd: Quarterly Plan")
        #expect(draft.plainBody.contains("---------- Forwarded message ----------"))
        #expect(draft.plainBody.contains("From: Bob <bob@example.com>"))
        #expect(draft.plainBody.contains("Subject: Quarterly Plan"))
        #expect(draft.plainBody.contains("Cc: carol@example.com"))
        #expect(draft.plainBody.contains("See details below."))

        // Does not duplicate Fwd: prefix
        var alreadyForwarded = original
        alreadyForwarded.subject = "Fwd: Quarterly Plan"
        let secondDraft = f.service.forwardDraft(of: alreadyForwarded, account: f.account)
        #expect(secondDraft.subject == "Fwd: Quarterly Plan")
    }

    @Test("Sends draft with attachments, appends to Sent when enabled, and deletes local draft")
    func sendsWithAttachmentsAppendsToSentAndDeletesDraft() async throws {
        let f = try await makeFixture(appendToSent: true)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-compose-test-\(UUID().uuidString).txt")
        let attachmentContent = Data("Hello attachment".utf8)
        try attachmentContent.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let draft = Draft(
            accountId: f.account.id,
            to: "\"Bob Smith\" <bob@example.com>, carol@example.com",
            cc: "dave@example.com",
            bcc: "secret@example.com",
            subject: "Quarterly Report",
            plainBody: "Please find the report attached.",
            attachmentPaths: [tempFile.path],
            inReplyTo: "<prev@example.com>"
        )

        let result = try await f.service.send(draft: draft)
        #expect(result.sentAppendWarning == nil)

        let sentMessages = await f.smtpClient.sentMessages
        #expect(sentMessages.count == 1)
        let sent = try #require(sentMessages.first)
        #expect(sent.from == EmailAddress(displayName: "Alice", address: "alice@example.com"))
        #expect(sent.to == [
            EmailAddress(displayName: "Bob Smith", address: "bob@example.com"),
            EmailAddress(displayName: nil, address: "carol@example.com"),
        ])
        #expect(sent.cc == [EmailAddress(displayName: nil, address: "dave@example.com")])
        #expect(sent.bcc == [EmailAddress(displayName: nil, address: "secret@example.com")])
        #expect(sent.inReplyTo == "<prev@example.com>")
        #expect(sent.attachments.count == 1)
        #expect(sent.attachments.first?.filename == tempFile.lastPathComponent)
        #expect(sent.attachments.first?.mimeType == "text/plain")
        #expect(sent.attachments.first?.data == attachmentContent)

        let appends = await f.imapClient.appends
        #expect(appends.count == 1)
        let appended = try #require(appends.first)
        #expect(appended.mailbox == "Sent")
        #expect(appended.flags == [.seen])
        let appendedText = String(decoding: appended.rawMessage, as: UTF8.self)
        #expect(appendedText.contains("Subject: Quarterly Report"))
        #expect(!appendedText.contains("secret@example.com"))

        let remainingDrafts = try await f.service.fetchDrafts()
        #expect(remainingDrafts.isEmpty)
    }

    @Test("Skips Sent append when account.appendToSent is false")
    func skipsSentAppendWhenDisabled() async throws {
        let f = try await makeFixture(appendToSent: false)

        let draft = Draft(
            accountId: f.account.id,
            to: "bob@example.com",
            subject: "No Sent Append",
            plainBody: "Gmail handles Sent automatically."
        )

        let result = try await f.service.send(draft: draft)
        #expect(result.sentAppendWarning == nil)

        #expect(await f.smtpClient.sentMessages.count == 1)
        #expect(await f.imapClient.appends.isEmpty)
        #expect(try await f.service.fetchDrafts().isEmpty)
    }

    @Test("Preserves local draft in SQLite when SMTP send fails")
    func preservesLocalDraftOnSMTPFailure() async throws {
        let f = try await makeFixture(appendToSent: true)
        await f.smtpClient.setSendError(
            SMTPError.commandFailed(command: "DATA", code: 550, message: "Mailbox unavailable")
        )

        let draft = Draft(
            accountId: f.account.id,
            to: "bob@example.com",
            subject: "Important Draft",
            plainBody: "Do not lose this text."
        )

        await #expect(throws: SMTPError.self) {
            _ = try await f.service.send(draft: draft)
        }

        let storedDrafts = try await f.service.fetchDrafts()
        #expect(storedDrafts.count == 1)
        #expect(storedDrafts.first?.subject == "Important Draft")
        #expect(storedDrafts.first?.plainBody == "Do not lose this text.")
        #expect(await f.imapClient.appends.isEmpty)
    }

    @Test("Deletes local draft and returns warning when appendToSent fails after SMTP success")
    func deletesDraftAndReturnsWarningWhenSentAppendFails() async throws {
        let f = try await makeFixture(appendToSent: true)
        await f.imapClient.setAppendError(
            IMAPError.commandFailed(command: "APPEND", status: "NO", message: "Quota exceeded")
        )

        let draft = Draft(
            accountId: f.account.id,
            to: "bob@example.com",
            subject: "Sent Once Only",
            plainBody: "Must not duplicate on retry."
        )

        let result = try await f.service.send(draft: draft)
        #expect(await f.smtpClient.sentMessages.count == 1)
        #expect(await f.imapClient.appends.isEmpty)
        #expect(try await f.service.fetchDrafts().isEmpty)
        #expect(result.sentAppendWarning?.contains("Quota exceeded") == true)
    }
}
