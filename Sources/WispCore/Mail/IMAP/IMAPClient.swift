import Foundation

public protocol IMAPClient: Sendable {
    func verifyConnection() async throws
    func disconnect() async
    func listMailboxes() async throws -> [RemoteMailbox]
    func mailboxStatus(mailbox: String) async throws -> MailboxStatus
    func fetchEnvelopes(mailbox: String, uidRange: ClosedRange<UInt32>) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope])
    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody
    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data
    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws
    func moveWithUIDMapping(mailbox: String, uids: [UInt32], to destination: String) async throws -> [UInt32: UInt32]
    func delete(mailbox: String, uids: [UInt32]) async throws
    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws
}

public extension IMAPClient {
    func verifyConnection() async throws {
        _ = try await listMailboxes()
    }

    func disconnect() async {}

    func moveWithUIDMapping(
        mailbox: String,
        uids: [UInt32],
        to destination: String
    ) async throws -> [UInt32: UInt32] {
        try await move(mailbox: mailbox, uids: uids, to: destination)
        return [:]
    }
}
