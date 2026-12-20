import Foundation
import Testing
@testable import WispCore

private actor ContentMockIMAPClient: IMAPClient {
    var bodies: [UInt32: ParsedBody] = [:]
    var attachments: [String: Data] = [:]

    private(set) var fetchBodyCalls: [(mailbox: String, uid: UInt32)] = []
    private(set) var fetchAttachmentCalls: [(mailbox: String, uid: UInt32, partId: String)] = []

    init(bodies: [UInt32: ParsedBody] = [:], attachments: [String: Data] = [:]) {
        self.bodies = bodies
        self.attachments = attachments
    }

    func listMailboxes() async throws -> [RemoteMailbox] { [] }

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
        fetchBodyCalls.append((mailbox, uid))
        guard let body = bodies[uid] else {
            throw IMAPError.messageNotFound(uid: uid)
        }
        return body
    }

    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        fetchAttachmentCalls.append((mailbox, uid, partId))
        guard let data = attachments["\(uid):\(partId)"] else {
            throw IMAPError.attachmentNotFound(uid: uid, partId: partId)
        }
        return data
    }

    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {}
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {}
    func delete(mailbox: String, uids: [UInt32]) async throws {}
    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {}
}

@Suite("MessageContentLoader")
struct MessageContentLoaderTests {
    private func makeFixture(
        client: ContentMockIMAPClient
    ) async throws -> (
        store: GRDBMailStore,
        loader: MessageContentLoader,
        account: Account,
        mailbox: Mailbox,
        message: Message,
        tempDir: URL
    ) {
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

        try await store.upsertMailboxes(
            [Mailbox(accountId: account.id, imapName: "INBOX", role: .inbox)],
            accountId: account.id
        )
        let mailbox = try #require(try await store.fetchMailboxes(accountId: account.id).first)
        let mailboxId = try #require(mailbox.id)

        let envelope = Message(
            accountId: account.id,
            mailboxId: mailboxId,
            uid: 42,
            from: "Bob <bob@example.com>",
            to: "alice@example.com",
            subject: "Quarterly Report",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try await store.upsertMessages([envelope])

        var fetchedMessages: [Message] = []
        for try await batch in store.observeMessages(scope: .mailbox(mailboxId)) {
            fetchedMessages = batch
            break
        }
        let message = try #require(fetchedMessages.first)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-loader-tests-\(UUID().uuidString)", isDirectory: true)

        let syncEngine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in client }
        )
        let loader = MessageContentLoader(
            mailStore: store,
            syncEngine: syncEngine,
            attachmentsDirectory: tempDir
        )

        return (store, loader, account, mailbox, message, tempDir)
    }

    @Test("Loads body on demand, caches in SQLite, and avoids repeat IMAP fetch")
    func loadsBodyAndCachesInSQLite() async throws {
        let parsed = ParsedBody(
            plain: "Hello from plain text",
            html: "<p>Hello from <b>HTML</b></p>",
            attachments: [
                ParsedAttachment(
                    partId: "2",
                    filename: "report.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 128
                )
            ]
        )
        let client = ContentMockIMAPClient(bodies: [42: parsed])
        let fixture = try await makeFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }

        // First call fetches from IMAP and persists to SQLite.
        let first = try await fixture.loader.loadBody(for: fixture.message)
        #expect(first.message.plainBody == "Hello from plain text")
        #expect(first.message.htmlBody == "<p>Hello from <b>HTML</b></p>")
        #expect(first.message.hasAttachments == true)
        #expect(first.attachments.count == 1)
        #expect(first.attachments.first?.filename == "report.pdf")
        #expect(await client.fetchBodyCalls.count == 1)
        #expect(await client.fetchBodyCalls.first?.mailbox == "INBOX")
        #expect(await client.fetchBodyCalls.first?.uid == 42)

        // Second call with cached message does not hit IMAP.
        let second = try await fixture.loader.loadBody(for: first.message)
        #expect(second.message.plainBody == "Hello from plain text")
        #expect(second.attachments.count == 1)
        #expect(await client.fetchBodyCalls.count == 1)

        // Third call with original stale message still hits SQLite cache rather than IMAP.
        let third = try await fixture.loader.loadBody(for: fixture.message)
        #expect(third.message.htmlBody == "<p>Hello from <b>HTML</b></p>")
        #expect(await client.fetchBodyCalls.count == 1)
    }

    @Test("Loads attachment on demand, caches on disk, and sanitizes traversal filenames")
    func loadsAttachmentCachesOnDiskAndSanitizesFilename() async throws {
        let payload = Data("PDF-BYTES-12345".utf8)
        let parsed = ParsedBody(
            plain: "See attached",
            html: nil,
            attachments: [
                ParsedAttachment(
                    partId: "2.1",
                    filename: "../../etc/passwd",
                    mimeType: "application/octet-stream",
                    sizeBytes: Int64(payload.count)
                )
            ]
        )
        let client = ContentMockIMAPClient(
            bodies: [42: parsed],
            attachments: ["42:2.1": payload]
        )
        let fixture = try await makeFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }

        let loaded = try await fixture.loader.loadBody(for: fixture.message)
        let attachment = try #require(loaded.attachments.first)
        let messageId = try #require(loaded.message.id)

        let url1 = try await fixture.loader.loadAttachment(attachment, message: loaded.message)
        #expect(await client.fetchAttachmentCalls.count == 1)
        #expect(FileManager.default.fileExists(atPath: url1.path))
        #expect(try Data(contentsOf: url1) == payload)

        // Verify path stays strictly under <cacheDir>/<accountId>/<messageId>/
        let expectedDir = fixture.tempDir
            .appendingPathComponent(fixture.account.id.uuidString, isDirectory: true)
            .appendingPathComponent(String(messageId), isDirectory: true)
            .standardizedFileURL.path
        #expect(url1.standardizedFileURL.path.hasPrefix(expectedDir + "/"))
        #expect(url1.lastPathComponent == "2.1-passwd")

        // Verify localPath persisted to SQLite.
        let persistedAttachments = try await fixture.store.fetchAttachments(messageId: messageId)
        #expect(persistedAttachments.first?.localPath == url1.path)

        // Second call returns cached file without hitting IMAP again.
        let refreshedAttachment = try #require(persistedAttachments.first)
        let url2 = try await fixture.loader.loadAttachment(refreshedAttachment, message: loaded.message)
        #expect(url2 == url1)
        #expect(await client.fetchAttachmentCalls.count == 1)
    }

    @Test("Sanitizes edge-case filenames safely")
    func sanitizesEdgeCaseFilenames() {
        #expect(MessageContentLoader.sanitizeFilename("../../etc/passwd") == "passwd")
        #expect(MessageContentLoader.sanitizeFilename(#"..\windows\secret.txt"#) == "secret.txt")
        #expect(MessageContentLoader.sanitizeFilename("...hidden") == "hidden")
        #expect(MessageContentLoader.sanitizeFilename("  .hidden ") == "hidden")
        #expect(MessageContentLoader.sanitizeFilename("..") == "attachment")
        #expect(MessageContentLoader.sanitizeFilename("") == "attachment")
        #expect(MessageContentLoader.sanitizeFilename("a:b/c:d.pdf") == "c_d.pdf")
    }

    @Test("Caps long attachment cache filenames within 255 UTF-8 bytes and preserves extension")
    func capsLongAttachmentCacheFilenames() async throws {
        let longASCII = String(repeating: "a", count: 300) + ".pdf"
        let cappedASCII = MessageContentLoader.makeCacheFilename(partId: "2.1", filename: longASCII)
        #expect(cappedASCII.utf8.count <= 255)
        #expect(cappedASCII.hasPrefix("2.1-"))
        #expect(cappedASCII.hasSuffix(".pdf"))

        let longMultibyte = String(repeating: "日", count: 120) + ".txt"
        let cappedMultibyte = MessageContentLoader.makeCacheFilename(partId: "3", filename: longMultibyte)
        #expect(cappedMultibyte.utf8.count <= 255)
        #expect(cappedMultibyte.hasPrefix("3-"))
        #expect(cappedMultibyte.hasSuffix(".txt"))

        let payload = Data("long-name-payload".utf8)
        let parsed = ParsedBody(
            plain: "Long attachment",
            html: nil,
            attachments: [
                ParsedAttachment(
                    partId: "2",
                    filename: longASCII,
                    mimeType: "application/pdf",
                    sizeBytes: Int64(payload.count)
                )
            ]
        )
        let client = ContentMockIMAPClient(
            bodies: [42: parsed],
            attachments: ["42:2": payload]
        )
        let fixture = try await makeFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }

        let loaded = try await fixture.loader.loadBody(for: fixture.message)
        let attachment = try #require(loaded.attachments.first)
        let url = try await fixture.loader.loadAttachment(attachment, message: loaded.message)
        #expect(url.lastPathComponent.utf8.count <= 255)
        #expect(url.lastPathComponent.hasSuffix(".pdf"))
        #expect(try Data(contentsOf: url) == payload)
    }
}
