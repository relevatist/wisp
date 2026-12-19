import Foundation

public protocol MailStore: Sendable {
    func saveAccount(_ account: Account) async throws
    func deleteAccount(id: UUID) async throws
    func fetchAccounts() async throws -> [Account]
    func observeAccounts() -> AsyncThrowingStream<[Account], Error>

    func upsertMailboxes(_ mailboxes: [Mailbox], accountId: UUID) async throws
    func deleteMailboxes(ids: [Int64]) async throws
    func fetchMailboxes(accountId: UUID) async throws -> [Mailbox]
    func observeMailboxes(accountId: UUID?) -> AsyncThrowingStream<[Mailbox], Error>
    func resetMailboxCache(mailboxId: Int64, uidValidity: UInt32?) async throws

    func upsertMessages(_ messages: [Message]) async throws
    func fetchMessage(id: Int64) async throws -> Message?
    func saveBody(messageId: Int64, plain: String?, html: String?, attachments: [Attachment]) async throws
    func fetchAttachments(messageId: Int64) async throws -> [Attachment]
    func updateAttachmentLocalPath(id: Int64, localPath: String?) async throws
    func updateMessageFlags(id: Int64, isRead: Bool?, isStarred: Bool?) async throws
    func moveMessage(id: Int64, toMailboxId: Int64, newUid: UInt32?) async throws
    func deleteMessage(id: Int64) async throws
    func search(query: String, accountId: UUID?) async throws -> [Message]
    func observeMessages(scope: MailboxScope) -> AsyncThrowingStream<[Message], Error>

    func saveDraft(_ draft: Draft) async throws -> Draft
    func deleteDraft(id: Int64) async throws
    func fetchDrafts(accountId: UUID?) async throws -> [Draft]
}

public extension MailStore {
    func observeMailboxes() -> AsyncThrowingStream<[Mailbox], Error> {
        observeMailboxes(accountId: nil)
    }

    func fetchDrafts() async throws -> [Draft] {
        try await fetchDrafts(accountId: nil)
    }

    func moveMessage(id: Int64, toMailboxId: Int64) async throws {
        try await moveMessage(id: id, toMailboxId: toMailboxId, newUid: nil)
    }
}
