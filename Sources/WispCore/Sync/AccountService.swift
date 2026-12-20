import Foundation
import NIOCore

public typealias IMAPClientFactory = @Sendable (IMAPAccountConfig) -> any IMAPClient
public typealias SMTPClientFactory = @Sendable (SMTPAccountConfig) -> any SMTPClient

public final class AccountService: Sendable {
    private let mailStore: any MailStore
    private let secretStore: any SecretStore
    private let imapClientFactory: IMAPClientFactory
    private let smtpClientFactory: SMTPClientFactory

    public init(
        mailStore: any MailStore,
        secretStore: any SecretStore,
        imapClientFactory: @escaping IMAPClientFactory = { NIOIMAPClient(config: $0, readIdleTimeout: .seconds(15)) },
        smtpClientFactory: @escaping SMTPClientFactory = { NativeSMTPClient(config: $0, readIdleTimeout: .seconds(15)) }
    ) {
        self.mailStore = mailStore
        self.secretStore = secretStore
        self.imapClientFactory = imapClientFactory
        self.smtpClientFactory = smtpClientFactory
    }

    public func saveAccount(_ account: Account, password: String?) async throws {
        if let password, !password.isEmpty {
            let previousPassword = try? await secretStore.readPassword(forAccountId: account.id)
            try await secretStore.savePassword(password, forAccountId: account.id)
            do {
                try await mailStore.saveAccount(account)
            } catch {
                if let previousPassword {
                    try? await secretStore.savePassword(previousPassword, forAccountId: account.id)
                } else {
                    try? await secretStore.deletePassword(forAccountId: account.id)
                }
                throw error
            }
        } else {
            try await mailStore.saveAccount(account)
        }
    }

    public func deleteAccount(id: UUID) async throws {
        try await mailStore.deleteAccount(id: id)
        try await secretStore.deletePassword(forAccountId: id)
    }

    public func testConnection(
        account: Account,
        password: String,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        onProgress?("Testing IMAP (\(account.imapHost):\(account.imapPort))...")
        let imapConfig = IMAPAccountConfig(account: account, password: password)
        let imapClient = imapClientFactory(imapConfig)
        do {
            try await imapClient.verifyConnection()
        } catch {
            await imapClient.disconnect()
            throw error
        }
        await imapClient.disconnect()

        onProgress?("Testing SMTP (\(account.smtpHost):\(account.smtpPort))...")
        let smtpConfig = SMTPAccountConfig(account: account, password: password)
        let smtpClient = smtpClientFactory(smtpConfig)
        try await smtpClient.verifyConnection()
    }

    public func fetchAccounts() async throws -> [Account] {
        try await mailStore.fetchAccounts()
    }

    public func observeAccounts() -> AsyncThrowingStream<[Account], Error> {
        mailStore.observeAccounts()
    }

    public func readPassword(forAccountId accountId: UUID) async throws -> String? {
        try await secretStore.readPassword(forAccountId: accountId)
    }
}
