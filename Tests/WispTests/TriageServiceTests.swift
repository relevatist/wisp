import Foundation
import Testing
@testable import WispCore

private actor TriageGate {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let current = waiters
        waiters.removeAll()
        for waiter in current {
            waiter.resume()
        }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            if signaled {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}

private actor TriageMockIMAPClient: IMAPClient {
    enum Operation: Sendable, Equatable {
        case storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags)
        case move(mailbox: String, uids: [UInt32], destination: String)
        case delete(mailbox: String, uids: [UInt32])
    }

    private(set) var operations: [Operation] = []
    private(set) var events: [String] = []
    private(set) var listMailboxesCallCount: Int = 0

    var storeFlagsFailuresRemaining: Int = 0
    var moveFailuresRemaining: Int = 0
    var deleteFailuresRemaining: Int = 0
    var moveUIDMappings: [UInt32: UInt32] = [:]

    var onStoreFlags: (@Sendable (String, [UInt32], MessageFlags, MessageFlags) async throws -> Void)?
    var onMove: (@Sendable (String, [UInt32], String) async throws -> Void)?
    var onDelete: (@Sendable (String, [UInt32]) async throws -> Void)?
    var onListMailboxes: (@Sendable () async -> Void)?

    func setStoreFlagsFailures(_ count: Int) {
        storeFlagsFailuresRemaining = count
    }

    func setMoveFailures(_ count: Int) {
        moveFailuresRemaining = count
    }

    func setDeleteFailures(_ count: Int) {
        deleteFailuresRemaining = count
    }

    func setMoveUIDMappings(_ mappings: [UInt32: UInt32]) {
        moveUIDMappings = mappings
    }

    func setOnStoreFlags(_ handler: (@Sendable (String, [UInt32], MessageFlags, MessageFlags) async throws -> Void)?) {
        onStoreFlags = handler
    }

    func setOnMove(_ handler: (@Sendable (String, [UInt32], String) async throws -> Void)?) {
        onMove = handler
    }

    func setOnListMailboxes(_ handler: (@Sendable () async -> Void)?) {
        onListMailboxes = handler
    }

    func recordEvent(_ event: String) {
        events.append(event)
    }

    func listMailboxes() async throws -> [RemoteMailbox] {
        listMailboxesCallCount += 1
        if let onListMailboxes {
            await onListMailboxes()
        }
        return []
    }

    func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        MailboxStatus(uidValidity: 1, uidNext: 1, messageCount: 0, unseenCount: 0)
    }

    func fetchEnvelopes(
        mailbox: String,
        uidRange: ClosedRange<UInt32>
    ) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) {
        (1, [])
    }

    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        ParsedBody(plain: nil, html: nil, attachments: [])
    }

    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        Data()
    }

    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {
        operations.append(.storeFlags(mailbox: mailbox, uids: uids, add: add, remove: remove))
        if let onStoreFlags {
            try await onStoreFlags(mailbox, uids, add, remove)
        }
        if storeFlagsFailuresRemaining > 0 {
            storeFlagsFailuresRemaining -= 1
            throw IMAPError.commandFailed(command: "STORE", status: "NO", message: "Transient failure")
        }
    }

    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {
        _ = try await moveWithUIDMapping(mailbox: mailbox, uids: uids, to: destination)
    }

    func moveWithUIDMapping(mailbox: String, uids: [UInt32], to destination: String) async throws -> [UInt32: UInt32] {
        operations.append(.move(mailbox: mailbox, uids: uids, destination: destination))
        if let onMove {
            try await onMove(mailbox, uids, destination)
        }
        if moveFailuresRemaining > 0 {
            moveFailuresRemaining -= 1
            throw IMAPError.commandFailed(command: "MOVE", status: "NO", message: "Move failed")
        }
        var result: [UInt32: UInt32] = [:]
        for uid in uids {
            if let mapped = moveUIDMappings[uid] {
                result[uid] = mapped
            }
        }
        return result
    }

    func delete(mailbox: String, uids: [UInt32]) async throws {
        operations.append(.delete(mailbox: mailbox, uids: uids))
        if let onDelete {
            try await onDelete(mailbox, uids)
        }
        if deleteFailuresRemaining > 0 {
            deleteFailuresRemaining -= 1
            throw IMAPError.commandFailed(command: "EXPUNGE", status: "NO", message: "Delete failed")
        }
    }

    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {}
}

@Suite("TriageService")
struct TriageServiceTests {
    private struct Fixture {
        let store: GRDBMailStore
        let client: TriageMockIMAPClient
        let service: TriageService
        let account: Account
        let inbox: Mailbox
        let archive: Mailbox
        let trash: Mailbox
        let projects: Mailbox
        let message: Message
    }

    private func makeFixture(includeTrash: Bool = true) async throws -> Fixture {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()

        let account = Account(
            displayName: "Work",
            email: "alice@example.com",
            imapHost: "imap.example.com",
            smtpHost: "smtp.example.com",
            username: "alice@example.com"
        )
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        var mailboxesToSave = [
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox),
            Mailbox(accountId: account.id, imapName: "Archive", role: .archive),
            Mailbox(accountId: account.id, imapName: "Projects", role: .custom),
        ]
        if includeTrash {
            mailboxesToSave.append(Mailbox(accountId: account.id, imapName: "Trash", role: .trash))
        }
        try await store.upsertMailboxes(mailboxesToSave, accountId: account.id)

        let savedMailboxes = try await store.fetchMailboxes(accountId: account.id)
        let inbox = try #require(savedMailboxes.first { $0.role == .inbox })
        let archive = try #require(savedMailboxes.first { $0.role == .archive })
        let projects = try #require(savedMailboxes.first { $0.imapName == "Projects" })
        let trash = savedMailboxes.first { $0.role == .trash }
            ?? Mailbox(id: -1, accountId: account.id, imapName: "Trash", role: .trash)

        let inboxId = try #require(inbox.id)
        try await store.upsertMessages([
            Message(
                accountId: account.id,
                mailboxId: inboxId,
                uid: 101,
                messageIdHeader: "<m101@example.com>",
                from: "bob@example.com",
                to: "alice@example.com",
                subject: "Hello",
                date: Date(timeIntervalSince1970: 1_700_000_000),
                isRead: false,
                isStarred: false,
                plainBody: "Hello world"
            ),
        ])

        var batch: [Message] = []
        for try await messages in store.observeMessages(scope: .mailbox(inboxId)) {
            batch = messages
            break
        }
        let message = try #require(batch.first)

        let client = TriageMockIMAPClient()
        let syncEngine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in client }
        )
        let service = TriageService(
            mailStore: store,
            syncEngine: syncEngine,
            retryDelays: [.zero, .zero, .zero]
        )

        return Fixture(
            store: store,
            client: client,
            service: service,
            account: account,
            inbox: inbox,
            archive: archive,
            trash: trash,
            projects: projects,
            message: message
        )
    }

    @Test("Optimistically updates read, star, move, archive, and trash in SQLite and replays on IMAP")
    func optimisticUpdatesAndIMAPReplay() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)
        let archiveId = try #require(f.archive.id)
        let projectsId = try #require(f.projects.id)
        let trashId = try #require(f.trash.id)

        await f.client.setMoveUIDMappings([101: 201, 201: 301, 301: 401])

        // Read
        try await f.service.setRead(message: f.message, isRead: true)
        #expect(try await f.store.fetchMessage(id: messageId)?.isRead == true)

        // Star
        try await f.service.setStarred(message: f.message, isStarred: true)
        #expect(try await f.store.fetchMessage(id: messageId)?.isStarred == true)

        // Move to custom folder -> reconciles UID to 201
        try await f.service.move(message: f.message, to: f.projects)
        #expect(try await f.store.fetchMessage(id: messageId)?.mailboxId == projectsId)
        await f.service.waitForPendingMutations(accountId: f.account.id)
        #expect(try await f.store.fetchMessage(id: messageId)?.uid == 201)

        // Archive -> targets UID 201, reconciles UID to 301
        try await f.service.archive(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId)?.mailboxId == archiveId)
        await f.service.waitForPendingMutations(accountId: f.account.id)
        #expect(try await f.store.fetchMessage(id: messageId)?.uid == 301)

        // Trash (moves to Trash) -> targets UID 301, reconciles UID to 401
        try await f.service.trash(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId)?.mailboxId == trashId)
        await f.service.waitForPendingMutations(accountId: f.account.id)
        #expect(try await f.store.fetchMessage(id: messageId)?.uid == 401)

        // Trash again while already in Trash -> deletes permanently using UID 401
        try await f.service.trash(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId) == nil)

        await f.service.waitForPendingMutations(accountId: f.account.id)

        let ops = await f.client.operations
        #expect(ops == [
            .storeFlags(mailbox: "INBOX", uids: [101], add: [.seen], remove: []),
            .storeFlags(mailbox: "INBOX", uids: [101], add: [.flagged], remove: []),
            .move(mailbox: "INBOX", uids: [101], destination: "Projects"),
            .move(mailbox: "Projects", uids: [201], destination: "Archive"),
            .move(mailbox: "Archive", uids: [301], destination: "Trash"),
            .delete(mailbox: "Trash", uids: [401]),
        ])
    }

    @Test("Deletes optimistic row and triggers refresh when move returns no COPYUID mapping")
    func unmappedMoveDeletesOptimisticRowAndRefreshes() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)
        let archiveId = try #require(f.archive.id)

        let refreshed = TriageGate()
        await f.client.setOnListMailboxes {
            await refreshed.signal()
        }

        try await f.service.archive(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId)?.mailboxId == archiveId)

        await f.service.waitForPendingMutations(accountId: f.account.id)
        await refreshed.wait()

        #expect(try await f.store.fetchMessage(id: messageId) == nil)
        #expect(await f.client.listMailboxesCallCount >= 1)
    }

    @Test("Back-to-back move followed immediately by setStarred targets mapped destination UID")
    func backToBackMoveAndStarUsesMappedDestinationUID() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)
        let projectsId = try #require(f.projects.id)

        let moveStarted = TriageGate()
        let releaseMove = TriageGate()
        await f.client.setMoveUIDMappings([101: 777])
        await f.client.setOnMove { _, _, _ in
            await moveStarted.signal()
            await releaseMove.wait()
        }

        // Enqueue move, wait until move is in-flight, then immediately enqueue setStarred.
        try await f.service.move(message: f.message, to: f.projects)
        await moveStarted.wait()

        try await f.service.setStarred(message: f.message, isStarred: true)

        await releaseMove.signal()
        await f.service.waitForPendingMutations(accountId: f.account.id)

        let updated = try #require(try await f.store.fetchMessage(id: messageId))
        #expect(updated.mailboxId == projectsId)
        #expect(updated.uid == 777)
        #expect(updated.isStarred == true)

        #expect(await f.client.operations == [
            .move(mailbox: "INBOX", uids: [101], destination: "Projects"),
            .storeFlags(mailbox: "Projects", uids: [777], add: [.flagged], remove: []),
        ])
    }

    @Test("Per-account FIFO queue executes mutations serially in submission order")
    func perAccountFIFOOrdering() async throws {
        let f = try await makeFixture()
        let startedFirst = TriageGate()
        let releaseFirst = TriageGate()

        await f.client.setOnStoreFlags { [client = f.client] _, _, _, _ in
            await client.recordEvent("storeFlags:start")
            await startedFirst.signal()
            await releaseFirst.wait()
            await client.recordEvent("storeFlags:end")
        }
        await f.client.setOnMove { [client = f.client] _, _, _ in
            await client.recordEvent("move:start")
            await client.recordEvent("move:end")
        }

        try await f.service.setRead(message: f.message, isRead: true)
        await startedFirst.wait()

        try await f.service.archive(message: f.message)
        await Task.yield()

        // Move must not have started while storeFlags is still blocked.
        #expect(await f.client.events == ["storeFlags:start"])

        await releaseFirst.signal()
        await f.service.waitForPendingMutations(accountId: f.account.id)

        #expect(await f.client.events == [
            "storeFlags:start",
            "storeFlags:end",
            "move:start",
            "move:end",
        ])
    }

    @Test("Retries transient IMAP errors and succeeds on attempt 3 without reverting")
    func retriesAndSucceedsOnThirdAttempt() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)

        await f.client.setStoreFlagsFailures(2)

        try await f.service.setStarred(message: f.message, isStarred: true)
        await f.service.waitForPendingMutations(accountId: f.account.id)

        #expect(try await f.store.fetchMessage(id: messageId)?.isStarred == true)
        #expect(await f.client.operations.count == 3)
    }

    @Test("Reverts flags and emits failure banner after exhausting 3 retries")
    func finalFailureRevertsFlagsAndEmitsBanner() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)

        await f.client.setStoreFlagsFailures(10)

        let stream = await f.service.failureStream()
        let bannerTask = Task<String?, Never> {
            for await msg in stream {
                return msg
            }
            return nil
        }

        try await f.service.setRead(message: f.message, isRead: true)
        #expect(try await f.store.fetchMessage(id: messageId)?.isRead == true)

        await f.service.waitForPendingMutations(accountId: f.account.id)

        #expect(try await f.store.fetchMessage(id: messageId)?.isRead == false)
        #expect(await f.client.operations.count == 4)

        let banner = await bannerTask.value
        #expect(banner?.contains("mark message as read") == true)
    }

    @Test("Reverts move back to original mailbox and UID after exhausting retries")
    func finalFailureRevertsMoveAndEmitsBanner() async throws {
        let f = try await makeFixture()
        let messageId = try #require(f.message.id)
        let inboxId = try #require(f.inbox.id)
        let archiveId = try #require(f.archive.id)

        await f.client.setMoveFailures(10)

        let stream = await f.service.failureStream()
        let bannerTask = Task<String?, Never> {
            for await msg in stream {
                return msg
            }
            return nil
        }

        try await f.service.archive(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId)?.mailboxId == archiveId)

        await f.service.waitForPendingMutations(accountId: f.account.id)

        let reverted = try #require(try await f.store.fetchMessage(id: messageId))
        #expect(reverted.mailboxId == inboxId)
        #expect(reverted.uid == 101)
        #expect(await f.client.operations.count == 4)

        let banner = await bannerTask.value
        #expect(banner?.contains("archive message") == true)
    }

    @Test("Reverts permanent delete by restoring message and attachments after exhausting retries")
    func finalFailureRevertsDeleteAndRestoresAttachments() async throws {
        let f = try await makeFixture(includeTrash: false)
        let messageId = try #require(f.message.id)
        let inboxId = try #require(f.inbox.id)

        try await f.store.saveBody(
            messageId: messageId,
            plain: "Body with attachment",
            html: "<p>Body with attachment</p>",
            attachments: [
                Attachment(
                    messageId: messageId,
                    partId: "2",
                    filename: "report.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 2048,
                    localPath: "/tmp/cached-report.pdf"
                ),
            ]
        )

        await f.client.setDeleteFailures(10)

        let stream = await f.service.failureStream()
        let bannerTask = Task<String?, Never> {
            for await msg in stream {
                return msg
            }
            return nil
        }

        try await f.service.trash(message: f.message)
        #expect(try await f.store.fetchMessage(id: messageId) == nil)

        await f.service.waitForPendingMutations(accountId: f.account.id)

        let restored = try #require(try await f.store.fetchMessage(id: messageId))
        #expect(restored.mailboxId == inboxId)
        #expect(restored.uid == 101)
        #expect(restored.plainBody == "Body with attachment")
        #expect(restored.hasAttachments == true)

        let restoredAttachments = try await f.store.fetchAttachments(messageId: messageId)
        #expect(restoredAttachments.count == 1)
        #expect(restoredAttachments.first?.filename == "report.pdf")
        #expect(restoredAttachments.first?.localPath == "/tmp/cached-report.pdf")

        let banner = await bannerTask.value
        #expect(banner?.contains("delete message") == true)
    }
}
