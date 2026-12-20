import Foundation
import Testing
@testable import WispCore

private actor AsyncGate {
    private var isSignaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        isSignaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if isSignaled {
            return
        }
        await withCheckedContinuation { continuation in
            if isSignaled {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}

private actor EventLog {
    private(set) var events: [String] = []

    func append(_ event: String) {
        events.append(event)
    }
}

private actor MockIMAPClient: IMAPClient {
    struct FetchRecord: Sendable, Equatable {
        let mailbox: String
        let range: ClosedRange<UInt32>
    }

    var mailboxes: [RemoteMailbox]
    var statuses: [String: MailboxStatus]
    var statusErrors: [String: any Error]
    var listError: (any Error)?
    var subjectPrefix: String
    var onFetchEnvelopes: (@Sendable (String, ClosedRange<UInt32>) async throws -> Void)?

    private(set) var fetchLog: [FetchRecord] = []
    private(set) var disconnectCount = 0

    init(
        mailboxes: [RemoteMailbox] = [],
        statuses: [String: MailboxStatus] = [:],
        statusErrors: [String: any Error] = [:],
        listError: (any Error)? = nil,
        subjectPrefix: String = "Message"
    ) {
        self.mailboxes = mailboxes
        self.statuses = statuses
        self.statusErrors = statusErrors
        self.listError = listError
        self.subjectPrefix = subjectPrefix
    }

    func setOnFetchEnvelopes(_ handler: (@Sendable (String, ClosedRange<UInt32>) async throws -> Void)?) {
        onFetchEnvelopes = handler
    }

    func disconnect() async {
        disconnectCount += 1
    }

    func listMailboxes() async throws -> [RemoteMailbox] {
        if let listError {
            throw listError
        }
        return mailboxes
    }

    func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        if let error = statusErrors[mailbox] {
            throw error
        }
        guard let status = statuses[mailbox] else {
            throw IMAPError.commandFailed(command: "STATUS", status: "NO", message: "Unknown mailbox \(mailbox)")
        }
        return status
    }

    func fetchEnvelopes(
        mailbox: String,
        uidRange: ClosedRange<UInt32>
    ) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) {
        fetchLog.append(FetchRecord(mailbox: mailbox, range: uidRange))
        if let onFetchEnvelopes {
            try await onFetchEnvelopes(mailbox, uidRange)
        }
        guard let status = statuses[mailbox] else {
            throw IMAPError.commandFailed(command: "FETCH", status: "NO", message: "Unknown mailbox \(mailbox)")
        }
        let maxUid = status.uidNext > 1 ? status.uidNext - 1 : 0
        guard maxUid >= uidRange.lowerBound else {
            return (status.uidValidity, [])
        }
        let upper = min(uidRange.upperBound, maxUid)
        let envelopes = (uidRange.lowerBound...upper).map { uid in
            RemoteEnvelope(
                uid: uid,
                messageIdHeader: "<\(mailbox)-\(uid)@example.com>",
                from: "sender@example.com",
                to: "alice@example.com",
                subject: "\(subjectPrefix) \(uid)",
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(uid)),
                flags: uid % 2 == 0 ? [.seen] : []
            )
        }
        return (status.uidValidity, envelopes)
    }

    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        ParsedBody(plain: "Body \(uid)", html: nil, attachments: [])
    }

    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        Data("attachment".utf8)
    }

    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {}
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {}
    func delete(mailbox: String, uids: [UInt32]) async throws {}
    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {}
}

@Suite("SyncEngine")
struct SyncEngineTests {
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
    func discoversMailboxesWithSpecialUseFallbackAndSkipsNoselect() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        let mock = MockIMAPClient(
            mailboxes: [
                RemoteMailbox(imapName: "INBOX"),
                RemoteMailbox(imapName: "[Gmail]", attributes: ["\\Noselect", "\\HasChildren"]),
                RemoteMailbox(imapName: "[Gmail]/Sent Mail", attributes: ["\\Sent"]),
                RemoteMailbox(imapName: "Archives"),
                RemoteMailbox(imapName: "Deleted Items"),
                RemoteMailbox(imapName: "Projects"),
            ],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 1, uidNext: 1, messageCount: 0, unseenCount: 0),
                "[Gmail]/Sent Mail": MailboxStatus(uidValidity: 2, uidNext: 1, messageCount: 0, unseenCount: 0),
                "Archives": MailboxStatus(uidValidity: 3, uidNext: 1, messageCount: 0, unseenCount: 0),
                "Deleted Items": MailboxStatus(uidValidity: 4, uidNext: 1, messageCount: 0, unseenCount: 0),
                "Projects": MailboxStatus(uidValidity: 5, uidNext: 1, messageCount: 0, unseenCount: 0),
            ]
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )
        await engine.refreshAccount(id: account.id)

        let mailboxes = try await store.fetchMailboxes(accountId: account.id)
        let rolesByName = Dictionary(uniqueKeysWithValues: mailboxes.map { ($0.imapName, $0.role) })

        #expect(rolesByName["[Gmail]"] == nil)
        #expect(rolesByName["INBOX"] == .inbox)
        #expect(rolesByName["[Gmail]/Sent Mail"] == .sent)
        #expect(rolesByName["Archives"] == .archive)
        #expect(rolesByName["Deleted Items"] == .trash)
        #expect(rolesByName["Projects"] == .custom)
    }

    @Test
    func discoveryPrunesDeletedMailboxesAndTheirMessages() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        try await store.upsertMailboxes([
            Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox, uidValidity: 1, lastSyncedUid: 1, lowestSyncedUid: 1),
            Mailbox(accountId: account.id, imapName: "OldFolder", role: .custom, uidValidity: 2, lastSyncedUid: 1, lowestSyncedUid: 1),
        ], accountId: account.id)
        let oldFolder = try #require(
            try await store.fetchMailboxes(accountId: account.id).first { $0.imapName == "OldFolder" }
        )
        let oldFolderId = try #require(oldFolder.id)
        try await store.upsertMessages([
            Message(
                accountId: account.id,
                mailboxId: oldFolderId,
                uid: 1,
                from: "sender@example.com",
                to: account.email,
                subject: "StaleFolderToken",
                date: Date(timeIntervalSince1970: 1_700_000_000)
            ),
        ])
        #expect(try await store.search(query: "StaleFolderToken", accountId: account.id).count == 1)

        let mock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 1, uidNext: 2, messageCount: 1, unseenCount: 0),
            ]
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )
        await engine.refreshAccount(id: account.id)

        let remaining = try await store.fetchMailboxes(accountId: account.id)
        #expect(remaining.map(\.imapName) == ["INBOX"])
        #expect(try await store.search(query: "StaleFolderToken", accountId: account.id).isEmpty)
    }

    @Test
    func phase1PrioritizesInboxAndReturnsBeforeDecoupledBackfillCompletes() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        let allowBackfill = AsyncGate()
        let mock = MockIMAPClient(
            mailboxes: [
                RemoteMailbox(imapName: "Archive", attributes: ["\\Archive"]),
                RemoteMailbox(imapName: "Sent", attributes: ["\\Sent"]),
                RemoteMailbox(imapName: "INBOX"),
            ],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 10, uidNext: 351, messageCount: 350, unseenCount: 10),
                "Sent": MailboxStatus(uidValidity: 20, uidNext: 21, messageCount: 20, unseenCount: 0),
                "Archive": MailboxStatus(uidValidity: 30, uidNext: 51, messageCount: 50, unseenCount: 0),
            ]
        )
        await mock.setOnFetchEnvelopes { mailbox, range in
            if mailbox == "INBOX" && range == 1...150 {
                await allowBackfill.wait()
            }
        }

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )

        // Phase 1 completes promptly even while Phase 2 backfill is gated.
        await engine.refreshAccount(id: account.id)
        #expect(await engine.currentStatus.isSyncing == false)

        let inboxAfterPhase1 = try #require(
            try await store.fetchMailboxes(accountId: account.id).first { $0.imapName == "INBOX" }
        )
        #expect(inboxAfterPhase1.lastSyncedUid == 350)
        #expect(inboxAfterPhase1.lowestSyncedUid == 151)

        await allowBackfill.signal()
        await engine.waitForBackfill(accountId: account.id)

        let log = await mock.fetchLog
        #expect(log == [
            MockIMAPClient.FetchRecord(mailbox: "INBOX", range: 151...350),
            MockIMAPClient.FetchRecord(mailbox: "Sent", range: 1...20),
            MockIMAPClient.FetchRecord(mailbox: "Archive", range: 1...50),
            MockIMAPClient.FetchRecord(mailbox: "INBOX", range: 1...150),
        ])

        let inboxAfterBackfill = try #require(
            try await store.fetchMailboxes(accountId: account.id).first { $0.imapName == "INBOX" }
        )
        #expect(inboxAfterBackfill.lastSyncedUid == 350)
        #expect(inboxAfterBackfill.lowestSyncedUid == 1)
    }

    @Test
    func phase2ResumesBackfillInBatchesFromStoredLowestSyncedUid() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        // Simulate persisted state after Phase 1 and partial backfill before an app restart.
        try await store.upsertMailboxes([
            Mailbox(
                accountId: account.id,
                imapName: "INBOX",
                role: .inbox,
                uidValidity: 42,
                lastSyncedUid: 1200,
                lowestSyncedUid: 701
            ),
        ], accountId: account.id)

        let mock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 42, uidNext: 1201, messageCount: 1200, unseenCount: 0),
            ]
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock },
            initialBatchSize: 200,
            backfillBatchSize: 500
        )
        await engine.refreshAccount(id: account.id)
        await engine.waitForBackfill(accountId: account.id)

        let log = await mock.fetchLog
        #expect(log == [
            MockIMAPClient.FetchRecord(mailbox: "INBOX", range: 201...700),
            MockIMAPClient.FetchRecord(mailbox: "INBOX", range: 1...200),
        ])

        let inbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        #expect(inbox.lastSyncedUid == 1200)
        #expect(inbox.lowestSyncedUid == 1)
    }

    @Test
    func backfillYieldsWhileInteractiveWorkIsActive() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        let mock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 7, uidNext: 1201, messageCount: 1200, unseenCount: 0),
            ]
        )

        let batch1Started = AsyncGate()
        let allowBatch1Finish = AsyncGate()
        let interactiveStarted = AsyncGate()
        let allowInteractiveFinish = AsyncGate()
        let events = EventLog()

        await mock.setOnFetchEnvelopes { _, range in
            if range == 501...1000 {
                await batch1Started.signal()
                await allowBatch1Finish.wait()
            } else if range == 1...500 {
                await events.append("batch2-started")
            }
        }

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock },
            initialBatchSize: 200,
            backfillBatchSize: 500
        )

        await engine.refreshAccount(id: account.id)
        await batch1Started.wait()

        let interactiveTask = Task {
            try await engine.runInteractive(accountId: account.id) { client in
                await events.append("interactive-started")
                await interactiveStarted.signal()
                await allowInteractiveFinish.wait()
                let body = try await client.fetchBody(mailbox: "INBOX", uid: 1200)
                await events.append("interactive-finished")
                return body
            }
        }

        await interactiveStarted.wait()
        await allowBatch1Finish.signal()

        for _ in 0..<15 {
            await Task.yield()
        }
        #expect(await events.events == ["interactive-started"])

        await allowInteractiveFinish.signal()
        let body = try await interactiveTask.value
        #expect(body.plain == "Body 1200")
        await engine.waitForBackfill(accountId: account.id)

        #expect(await events.events == [
            "interactive-started",
            "interactive-finished",
            "batch2-started",
        ])
    }

    @Test
    func uidValidityMismatchResetsLocalMailboxCacheAndResyncs() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        try await store.upsertMailboxes([
            Mailbox(
                accountId: account.id,
                imapName: "INBOX",
                role: .inbox,
                uidValidity: 100,
                lastSyncedUid: 10,
                lowestSyncedUid: 1
            ),
        ], accountId: account.id)
        let inbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        let inboxId = try #require(inbox.id)

        try await store.upsertMessages([
            Message(
                accountId: account.id,
                mailboxId: inboxId,
                uid: 5,
                from: "stale@example.com",
                to: account.email,
                subject: "StaleOldMessage",
                date: Date(timeIntervalSince1970: 1_600_000_000)
            ),
        ])

        let mock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 200, uidNext: 4, messageCount: 3, unseenCount: 1),
            ],
            subjectPrefix: "FreshMsg"
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )
        await engine.refreshAccount(id: account.id)
        await engine.waitForBackfill(accountId: account.id)

        let updatedInbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        #expect(updatedInbox.uidValidity == 200)
        #expect(updatedInbox.lastSyncedUid == 3)
        #expect(updatedInbox.lowestSyncedUid == 1)

        let staleResults = try await store.search(query: "StaleOldMessage", accountId: account.id)
        #expect(staleResults.isEmpty)

        let freshResults = try await store.search(query: "FreshMsg", accountId: account.id)
        #expect(freshResults.count == 3)
    }

    @Test
    func incrementalSyncFetchesOnlyNewUids() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        try await store.upsertMailboxes([
            Mailbox(
                accountId: account.id,
                imapName: "INBOX",
                role: .inbox,
                uidValidity: 100,
                lastSyncedUid: 50,
                lowestSyncedUid: 1
            ),
        ], accountId: account.id)

        let mock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 100, uidNext: 54, messageCount: 53, unseenCount: 3),
            ]
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )
        await engine.refreshAccount(id: account.id)

        #expect(await mock.fetchLog == [
            MockIMAPClient.FetchRecord(mailbox: "INBOX", range: 51...53),
        ])

        let inbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        #expect(inbox.lastSyncedUid == 53)

        // Running again with no new UIDs should perform zero envelope fetches.
        await engine.refreshAccount(id: account.id)
        #expect(await mock.fetchLog.count == 1)
    }

    @Test
    func perMailboxErrorDoesNotAbortRemainingMailboxes() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let account = makeAccount()
        try await store.saveAccount(account)
        try await secrets.savePassword("secret", forAccountId: account.id)

        let mock = MockIMAPClient(
            mailboxes: [
                RemoteMailbox(imapName: "INBOX"),
                RemoteMailbox(imapName: "BrokenFolder"),
                RemoteMailbox(imapName: "Sent", attributes: ["\\Sent"]),
            ],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 1, uidNext: 4, messageCount: 3, unseenCount: 0),
                "Sent": MailboxStatus(uidValidity: 2, uidNext: 3, messageCount: 2, unseenCount: 0),
            ],
            statusErrors: [
                "BrokenFolder": IMAPError.commandFailed(command: "STATUS", status: "NO", message: "Mailbox locked"),
            ],
            subjectPrefix: "FolderIsolation"
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in mock }
        )
        await engine.refreshAccount(id: account.id)

        let messages = try await store.search(query: "FolderIsolation", accountId: account.id)
        #expect(messages.count == 5)

        let lastError = try #require(await engine.currentStatus.lastError)
        #expect(lastError.contains("BrokenFolder"))
        #expect(lastError.contains("Mailbox locked"))
    }

    @Test
    func multiAccountRefreshIsolatesErrorsAndDisconnectClearsDeletedAccountError() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()

        let failingAccount = makeAccount(displayName: "Failing", email: "fail@example.com")
        let healthyAccount = makeAccount(displayName: "Healthy", email: "ok@example.com")
        try await store.saveAccount(failingAccount)
        try await store.saveAccount(healthyAccount)
        try await secrets.savePassword("bad-pass", forAccountId: failingAccount.id)
        try await secrets.savePassword("good-pass", forAccountId: healthyAccount.id)

        let failingMock = MockIMAPClient(listError: IMAPError.authenticationFailed("Invalid login"))
        let healthyMock = MockIMAPClient(
            mailboxes: [RemoteMailbox(imapName: "INBOX")],
            statuses: [
                "INBOX": MailboxStatus(uidValidity: 5, uidNext: 4, messageCount: 3, unseenCount: 1),
            ],
            subjectPrefix: "HealthyMsg"
        )

        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { config in
                config.username == "fail@example.com" ? failingMock : healthyMock
            }
        )

        await engine.refreshAll()

        let healthyMessages = try await store.search(query: "HealthyMsg", accountId: healthyAccount.id)
        #expect(healthyMessages.count == 3)

        let status = await engine.currentStatus
        #expect(status.isSyncing == false)
        #expect(status.lastSyncedAt != nil)
        let lastError = try #require(status.lastError)
        #expect(lastError.contains("Failing"))
        #expect(lastError.contains("Invalid login"))

        // Disconnecting the failing account clears its stale error without affecting other accounts.
        await engine.disconnectAccount(id: failingAccount.id)
        #expect(await engine.currentStatus.lastError == nil)
        #expect(await failingMock.disconnectCount == 1)
    }
}
