import Foundation
import Testing
@testable import WispCore

private actor StubIMAPClient: IMAPClient {
    var listError: (any Error)?
    private(set) var listCallCount = 0
    private(set) var disconnectCallCount = 0

    init(listError: (any Error)? = nil) {
        self.listError = listError
    }

    func listMailboxes() async throws -> [RemoteMailbox] {
        listCallCount += 1
        if let listError {
            throw listError
        }
        return [RemoteMailbox(imapName: "INBOX")]
    }

    func disconnect() async {
        disconnectCallCount += 1
    }

    func mailboxStatus(mailbox: String) async throws -> MailboxStatus {
        MailboxStatus(uidValidity: 1, uidNext: 1, messageCount: 0, unseenCount: 0)
    }

    func fetchEnvelopes(mailbox: String, uidRange: ClosedRange<UInt32>) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope]) {
        (1, [])
    }

    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody {
        ParsedBody(plain: nil, html: nil, attachments: [])
    }

    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data {
        Data()
    }

    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws {}
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws {}
    func delete(mailbox: String, uids: [UInt32]) async throws {}
    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws {}
}

private actor StubSMTPClient: SMTPClient {
    var verifyError: (any Error)?
    private(set) var verifyCallCount = 0

    init(verifyError: (any Error)? = nil) {
        self.verifyError = verifyError
    }

    func send(_ message: OutgoingMIMEMessage) async throws {}

    func verifyConnection() async throws {
        verifyCallCount += 1
        if let verifyError {
            throw verifyError
        }
    }
}

private struct FailingSecretStore: SecretStore {
    let error: any Error

    func savePassword(_ password: String, forAccountId accountId: UUID) async throws {
        throw error
    }

    func readPassword(forAccountId accountId: UUID) async throws -> String? {
        nil
    }

    func deletePassword(forAccountId accountId: UUID) async throws {}
}

private final class ConfigRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _imapConfigs: [IMAPAccountConfig] = []
    private var _smtpConfigs: [SMTPAccountConfig] = []

    var imapConfigs: [IMAPAccountConfig] {
        lock.withLock { _imapConfigs }
    }

    var smtpConfigs: [SMTPAccountConfig] {
        lock.withLock { _smtpConfigs }
    }

    func recordIMAP(_ config: IMAPAccountConfig) {
        lock.withLock { _imapConfigs.append(config) }
    }

    func recordSMTP(_ config: SMTPAccountConfig) {
        lock.withLock { _smtpConfigs.append(config) }
    }
}

@Suite("AccountService")
struct AccountServiceTests {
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
    func addAccountStoresPasswordInSecretStoreAndNeverInSQLite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-account-service-\(UUID().uuidString)", isDirectory: true)
        let dbURL = dir.appendingPathComponent("wisp.sqlite")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try GRDBMailStore(path: dbURL.path)
        let secrets = InMemorySecretStore()
        let service = AccountService(mailStore: store, secretStore: secrets)

        let account = makeAccount()
        let secretPassword = "wisp-super-secret-password-987654"
        try await service.saveAccount(account, password: secretPassword)

        let fetched = try await service.fetchAccounts()
        #expect(fetched == [account])
        #expect(try await service.readPassword(forAccountId: account.id) == secretPassword)

        let rawSQLiteData = try Data(contentsOf: dbURL)
        #expect(rawSQLiteData.range(of: Data(secretPassword.utf8)) == nil)
    }

    @Test
    func saveAccountDoesNotLeaveOrphanAccountWhenSecretStoreFails() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = FailingSecretStore(error: SecretStoreError.keychainError(-25293))
        let service = AccountService(mailStore: store, secretStore: secrets)

        let account = makeAccount()
        await #expect(throws: SecretStoreError.keychainError(-25293)) {
            try await service.saveAccount(account, password: "secret")
        }

        #expect(try await service.fetchAccounts().isEmpty)
    }

    @Test
    func editAccountPreservesPasswordWhenBlankAndUpdatesWhenProvided() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let service = AccountService(mailStore: store, secretStore: secrets)

        var account = makeAccount()
        try await service.saveAccount(account, password: "initial-password")

        account.displayName = "Work"
        account.appendToSent = false
        try await service.saveAccount(account, password: nil)
        #expect(try await service.readPassword(forAccountId: account.id) == "initial-password")

        account.displayName = "Work Updated"
        try await service.saveAccount(account, password: "")
        #expect(try await service.readPassword(forAccountId: account.id) == "initial-password")

        try await service.saveAccount(account, password: "rotated-password")
        #expect(try await service.readPassword(forAccountId: account.id) == "rotated-password")

        let fetched = try #require(try await service.fetchAccounts().first)
        #expect(fetched.displayName == "Work Updated")
        #expect(fetched.appendToSent == false)
    }

    @Test
    func deleteAccountRemovesFromMailStoreAndSecretStore() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let service = AccountService(mailStore: store, secretStore: secrets)

        let account = makeAccount()
        try await service.saveAccount(account, password: "secret")
        #expect(try await service.fetchAccounts().count == 1)
        #expect(try await service.readPassword(forAccountId: account.id) == "secret")

        try await service.deleteAccount(id: account.id)
        #expect(try await service.fetchAccounts().isEmpty)
        #expect(try await service.readPassword(forAccountId: account.id) == nil)
    }

    @Test
    func testConnectionSucceedsWhenIMAPAndSMTPSucceed() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let imapStub = StubIMAPClient()
        let smtpStub = StubSMTPClient()
        let recorder = ConfigRecorder()

        let service = AccountService(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { config in
                recorder.recordIMAP(config)
                return imapStub
            },
            smtpClientFactory: { config in
                recorder.recordSMTP(config)
                return smtpStub
            }
        )

        let account = makeAccount()
        try await service.testConnection(account: account, password: "app-password")

        #expect(await imapStub.listCallCount == 1)
        #expect(await imapStub.disconnectCallCount == 1)
        #expect(await smtpStub.verifyCallCount == 1)
        #expect(recorder.imapConfigs == [IMAPAccountConfig(account: account, password: "app-password")])
        #expect(recorder.smtpConfigs == [SMTPAccountConfig(account: account, password: "app-password")])
    }

    @Test
    func testConnectionThrowsOnIMAPFailure() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let imapStub = StubIMAPClient(listError: IMAPError.authenticationFailed("Bad credentials"))
        let smtpStub = StubSMTPClient()

        let service = AccountService(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in imapStub },
            smtpClientFactory: { _ in smtpStub }
        )

        let account = makeAccount()
        await #expect(throws: IMAPError.authenticationFailed("Bad credentials")) {
            try await service.testConnection(account: account, password: "wrong")
        }
        #expect(await imapStub.disconnectCallCount == 1)
        #expect(await smtpStub.verifyCallCount == 0)
    }

    @Test
    func testConnectionThrowsOnSMTPError() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let imapStub = StubIMAPClient()
        let smtpStub = StubSMTPClient(verifyError: SMTPError.authenticationFailed("Invalid login"))

        let service = AccountService(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: { _ in imapStub },
            smtpClientFactory: { _ in smtpStub }
        )

        let account = makeAccount()
        await #expect(throws: SMTPError.authenticationFailed("Invalid login")) {
            try await service.testConnection(account: account, password: "wrong")
        }
        #expect(await imapStub.listCallCount == 1)
        #expect(await smtpStub.verifyCallCount == 1)
    }
}
