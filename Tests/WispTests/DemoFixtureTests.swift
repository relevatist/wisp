#if DEBUG
import Foundation
import Testing
@testable import WispCore

@Suite("DemoFixture")
struct DemoFixtureTests {
    @Test
    func seedsInMemoryStoreWithAccountsMailboxesAndBodies() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let fixedNow = Date(timeIntervalSince1970: 1_766_300_000)

        let result = try await DemoFixture.seed(into: store, secretStore: secrets, now: fixedNow)

        #expect(result.accounts.count == 2)
        for account in result.accounts {
            let mailboxes = try await store.fetchMailboxes(accountId: account.id)
            let roles = Set(mailboxes.map(\.role))
            #expect(roles == [.inbox, .sent, .archive, .trash])
            let password = try await secrets.readPassword(forAccountId: account.id)
            #expect(password != nil)
        }

        #expect(result.inboxMessages.count == 7)
        #expect(result.inboxMessages.contains(where: { !$0.isRead }))
        #expect(result.inboxMessages.contains(where: { $0.isRead }))
        #expect(result.inboxMessages.contains(where: { $0.isStarred }))

        for message in result.inboxMessages {
            #expect(message.id != nil)
            let body = try #require(message.plainBody)
            #expect(!body.isEmpty)
        }

        let selectedId = try #require(result.selectedMessageId)
        let selected = try #require(result.inboxMessages.first(where: { $0.id == selectedId }))
        #expect(selected.isRead)
        #expect(selected.plainBody != nil)
    }

    @Test
    func contentLoaderServesSeededMessageWithoutNetwork() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: DemoFixture.disabledIMAPClientFactory
        )
        let loader = MessageContentLoader(mailStore: store, syncEngine: engine)

        let result = try await DemoFixture.seed(into: store, secretStore: secrets)
        let selected = try #require(result.inboxMessages.first(where: { $0.id == result.selectedMessageId }))

        let (loaded, attachments) = try await loader.loadBody(for: selected)
        #expect(loaded.plainBody == selected.plainBody)
        #expect(attachments.isEmpty)
    }

    @Test
    func searchWorksOnSeededMessages() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        _ = try await DemoFixture.seed(into: store, secretStore: secrets)

        let hits = try await store.search(query: "keybindings", accountId: nil)
        #expect(hits.count == 1)
    }

    @Test
    func demoCopyFollowsCalmAsciiRules() async throws {
        let store = try GRDBMailStore.inMemory()
        let secrets = InMemorySecretStore()
        let result = try await DemoFixture.seed(into: store, secretStore: secrets)

        var allMessages: [Message] = []
        for mailbox in result.mailboxes {
            let mailboxId = try #require(mailbox.id)
            for try await messages in store.observeMessages(scope: .mailbox(mailboxId)) {
                allMessages.append(contentsOf: messages)
                break
            }
        }

        #expect(allMessages.count == 12)
        for message in allMessages {
            let texts = [
                message.from,
                message.to,
                message.cc ?? "",
                message.subject,
                message.snippet,
                message.plainBody ?? "",
            ]
            for text in texts {
                let isASCII = text.allSatisfy(\.isASCII)
                #expect(isASCII)
                #expect(!text.contains("!"))
            }
        }
    }

    @Test
    func disabledClientFactoriesRejectNetworkCalls() async throws {
        let account = Account(
            displayName: "Demo",
            email: "demo@example.org",
            imapHost: "imap.example.org",
            smtpHost: "smtp.example.org",
            username: "demo@example.org"
        )
        let imapClient = DemoFixture.disabledIMAPClientFactory(IMAPAccountConfig(account: account, password: "x"))
        let smtpClient = DemoFixture.disabledSMTPClientFactory(SMTPAccountConfig(account: account, password: "x"))

        await #expect(throws: DemoFixtureError.networkDisabled) {
            try await imapClient.verifyConnection()
        }
        await #expect(throws: DemoFixtureError.networkDisabled) {
            try await smtpClient.verifyConnection()
        }
    }
}
#endif
