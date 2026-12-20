import Foundation
import GRDB

extension Account: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "accounts"
}

extension Mailbox: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "mailboxes"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension Message: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "messages"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension Attachment: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "attachments"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension Draft: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "drafts"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Local SQLite + FTS5 store backed by GRDB (WAL mode for file-backed stores).
/// SQLite is intentionally a local cache rather than synced over iCloud: IMAP is the source of truth
/// for mail, and future settings/credentials sync can use iCloud KVS/CloudKit + synchronizable Keychain
/// without changing the GRDB schema.
public final class GRDBMailStore: MailStore, Sendable {
    private let dbWriter: any DatabaseWriter

    public static func defaultDatabaseURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = appSupport.appendingPathComponent("Wisp", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("wisp.sqlite", isDirectory: false)
    }

    public convenience init() throws {
        let url = try Self.defaultDatabaseURL()
        try self.init(path: url.path)
    }

    public init(path: String) throws {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        let dbPool = try DatabasePool(path: path, configuration: config)
        try Self.migrator.migrate(dbPool)
        self.dbWriter = dbPool
    }

    public static func inMemory() throws -> GRDBMailStore {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let dbQueue = try DatabaseQueue(configuration: config)
        try migrator.migrate(dbQueue)
        return GRDBMailStore(dbWriter: dbQueue)
    }

    private init(dbWriter: any DatabaseWriter) {
        self.dbWriter = dbWriter
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial_schema") { db in
            try db.create(table: "accounts") { t in
                t.primaryKey("id", .blob).notNull()
                t.column("displayName", .text).notNull()
                t.column("email", .text).notNull()
                t.column("imapHost", .text).notNull()
                t.column("imapPort", .integer).notNull()
                t.column("imapSecurity", .text).notNull()
                t.column("smtpHost", .text).notNull()
                t.column("smtpPort", .integer).notNull()
                t.column("smtpSecurity", .text).notNull()
                t.column("username", .text).notNull()
                t.column("appendToSent", .boolean).notNull().defaults(to: true)
            }

            try db.create(table: "mailboxes") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .blob)
                    .notNull()
                    .references("accounts", onDelete: .cascade)
                t.column("imapName", .text).notNull()
                t.column("role", .text).notNull()
                t.column("uidValidity", .integer)
                t.column("lastSyncedUid", .integer).notNull().defaults(to: 0)
                t.column("lowestSyncedUid", .integer)
                t.uniqueKey(["accountId", "imapName"])
            }
            try db.create(index: "idx_mailboxes_account_role", on: "mailboxes", columns: ["accountId", "role"])

            try db.create(table: "messages") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .blob)
                    .notNull()
                    .references("accounts", onDelete: .cascade)
                t.column("mailboxId", .integer)
                    .notNull()
                    .references("mailboxes", onDelete: .cascade)
                t.column("uid", .integer).notNull()
                t.column("messageIdHeader", .text)
                t.column("from", .text).notNull()
                t.column("to", .text).notNull()
                t.column("cc", .text)
                t.column("subject", .text).notNull()
                t.column("snippet", .text).notNull()
                t.column("date", .datetime).notNull()
                t.column("isRead", .boolean).notNull().defaults(to: false)
                t.column("isStarred", .boolean).notNull().defaults(to: false)
                t.column("hasAttachments", .boolean).notNull().defaults(to: false)
                t.column("plainBody", .text)
                t.column("htmlBody", .text)
                t.uniqueKey(["mailboxId", "uid"])
            }
            try db.create(index: "idx_messages_mailbox_date", on: "messages", columns: ["mailboxId", "date"])
            try db.create(index: "idx_messages_account_date", on: "messages", columns: ["accountId", "date"])

            try db.create(table: "attachments") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("messageId", .integer)
                    .notNull()
                    .references("messages", onDelete: .cascade)
                t.column("partId", .text).notNull()
                t.column("filename", .text).notNull()
                t.column("mimeType", .text).notNull()
                t.column("sizeBytes", .integer).notNull()
                t.column("localPath", .text)
                t.uniqueKey(["messageId", "partId"])
            }

            try db.create(table: "drafts") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .blob)
                    .notNull()
                    .references("accounts", onDelete: .cascade)
                t.column("to", .text).notNull()
                t.column("cc", .text)
                t.column("bcc", .text)
                t.column("subject", .text).notNull()
                t.column("plainBody", .text).notNull()
                t.column("attachmentPaths", .text).notNull()
                t.column("inReplyTo", .text)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_drafts_account_updated", on: "drafts", columns: ["accountId", "updatedAt"])

            try db.create(virtualTable: "messages_fts", using: FTS5()) { t in
                t.synchronize(withTable: "messages")
                t.tokenizer = .unicode61()
                t.column("subject")
                t.column("from")
                t.column("plainBody")
            }
        }

        return migrator
    }

    // MARK: - Accounts

    public func saveAccount(_ account: Account) async throws {
        try await dbWriter.write { db in
            if try Account.exists(db, key: account.id) {
                try account.update(db)
            } else {
                try account.insert(db)
            }
        }
    }

    public func deleteAccount(id: UUID) async throws {
        try await dbWriter.write { db in
            // Delete messages explicitly first so SQLite triggers keep messages_fts in sync.
            try Message
                .filter(Column("accountId") == id)
                .deleteAll(db)
            try Account.deleteOne(db, key: id)
        }
    }

    public func fetchAccounts() async throws -> [Account] {
        try await dbWriter.read { db in
            try Account
                .order(Column("displayName").asc, Column("email").asc)
                .fetchAll(db)
        }
    }

    public func observeAccounts() -> AsyncThrowingStream<[Account], Error> {
        observe { db in
            try Account
                .order(Column("displayName").asc, Column("email").asc)
                .fetchAll(db)
        }
    }

    // MARK: - Mailboxes

    public func upsertMailboxes(_ mailboxes: [Mailbox], accountId: UUID) async throws {
        try await dbWriter.write { db in
            for var mailbox in mailboxes {
                mailbox.accountId = accountId
                if let existing = try Mailbox
                    .filter(Column("accountId") == accountId && Column("imapName") == mailbox.imapName)
                    .fetchOne(db)
                {
                    mailbox.id = existing.id
                    try mailbox.update(db)
                } else {
                    try mailbox.insert(db)
                }
            }
        }
    }

    public func deleteMailboxes(ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await dbWriter.write { db in
            // Delete messages explicitly first so SQLite triggers keep messages_fts in sync.
            try Message
                .filter(ids.contains(Column("mailboxId")))
                .deleteAll(db)
            try Mailbox
                .filter(ids.contains(Column("id")))
                .deleteAll(db)
        }
    }

    public func fetchMailboxes(accountId: UUID) async throws -> [Mailbox] {
        try await dbWriter.read { db in
            try Mailbox
                .filter(Column("accountId") == accountId)
                .order(Column("imapName").asc)
                .fetchAll(db)
        }
    }

    public func observeMailboxes(accountId: UUID?) -> AsyncThrowingStream<[Mailbox], Error> {
        observe { db in
            var request = Mailbox.all()
            if let accountId {
                request = request.filter(Column("accountId") == accountId)
            }
            return try request
                .order(Column("imapName").asc)
                .fetchAll(db)
        }
    }

    public func resetMailboxCache(mailboxId: Int64, uidValidity: UInt32?) async throws {
        try await dbWriter.write { db in
            try Message
                .filter(Column("mailboxId") == mailboxId)
                .deleteAll(db)
            try db.execute(
                sql: """
                UPDATE mailboxes
                SET uidValidity = ?, lastSyncedUid = 0, lowestSyncedUid = NULL
                WHERE id = ?
                """,
                arguments: [uidValidity, mailboxId]
            )
        }
    }

    // MARK: - Messages

    public func upsertMessages(_ messages: [Message]) async throws {
        try await dbWriter.write { db in
            for var message in messages {
                if let existing = try Message
                    .filter(Column("mailboxId") == message.mailboxId && Column("uid") == message.uid)
                    .fetchOne(db)
                {
                    message.id = existing.id
                    message.plainBody = message.plainBody ?? existing.plainBody
                    message.htmlBody = message.htmlBody ?? existing.htmlBody
                    message.hasAttachments = message.hasAttachments || existing.hasAttachments
                    if message.snippet.isEmpty {
                        message.snippet = existing.snippet
                    }
                    try message.update(db)
                } else {
                    try message.insert(db)
                }
            }
        }
    }

    public func fetchMessage(id: Int64) async throws -> Message? {
        try await dbWriter.read { db in
            try Message.fetchOne(db, key: id)
        }
    }

    public func saveBody(
        messageId: Int64,
        plain: String?,
        html: String?,
        attachments: [Attachment]
    ) async throws {
        try await dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE messages
                SET plainBody = ?, htmlBody = ?, hasAttachments = ?
                WHERE id = ?
                """,
                arguments: [plain, html, !attachments.isEmpty, messageId]
            )

            let existingAttachments = try Attachment
                .filter(Column("messageId") == messageId)
                .fetchAll(db)
            let existingByPartId = Dictionary(uniqueKeysWithValues: existingAttachments.map { ($0.partId, $0) })
            let incomingPartIds = Set(attachments.map(\.partId))

            for existing in existingAttachments where !incomingPartIds.contains(existing.partId) {
                if let existingId = existing.id {
                    try Attachment.deleteOne(db, key: existingId)
                }
            }

            for var attachment in attachments {
                attachment.messageId = messageId
                if let existing = existingByPartId[attachment.partId] {
                    attachment.id = existing.id
                    attachment.localPath = attachment.localPath ?? existing.localPath
                    try attachment.update(db)
                } else {
                    try attachment.insert(db)
                }
            }
        }
    }

    public func fetchAttachments(messageId: Int64) async throws -> [Attachment] {
        try await dbWriter.read { db in
            try Attachment
                .filter(Column("messageId") == messageId)
                .order(Column("partId").asc)
                .fetchAll(db)
        }
    }

    public func updateAttachmentLocalPath(id: Int64, localPath: String?) async throws {
        try await dbWriter.write { db in
            try db.execute(
                sql: "UPDATE attachments SET localPath = ? WHERE id = ?",
                arguments: [localPath, id]
            )
        }
    }

    public func updateMessageFlags(id: Int64, isRead: Bool?, isStarred: Bool?) async throws {
        try await dbWriter.write { db in
            guard var message = try Message.fetchOne(db, key: id) else {
                return
            }
            if let isRead {
                message.isRead = isRead
            }
            if let isStarred {
                message.isStarred = isStarred
            }
            try message.update(db)
        }
    }

    public func moveMessage(id: Int64, toMailboxId: Int64, newUid: UInt32?) async throws {
        try await dbWriter.write { db in
            guard var message = try Message.fetchOne(db, key: id) else {
                return
            }
            if message.mailboxId == toMailboxId && (newUid == nil || newUid == message.uid) {
                return
            }

            let targetUid: UInt32
            if let newUid {
                if let duplicate = try Message
                    .filter(
                        Column("mailboxId") == toMailboxId
                            && Column("uid") == newUid
                            && Column("id") != id
                    )
                    .fetchOne(db),
                    let duplicateId = duplicate.id
                {
                    message.plainBody = message.plainBody ?? duplicate.plainBody
                    message.htmlBody = message.htmlBody ?? duplicate.htmlBody
                    message.hasAttachments = message.hasAttachments || duplicate.hasAttachments
                    if message.snippet.isEmpty {
                        message.snippet = duplicate.snippet
                    }
                    let existingPartIds = Set(try String.fetchAll(
                        db,
                        sql: "SELECT partId FROM attachments WHERE messageId = ?",
                        arguments: [id]
                    ))
                    let duplicateAttachments = try Attachment
                        .filter(Column("messageId") == duplicateId)
                        .fetchAll(db)
                    for var attachment in duplicateAttachments where !existingPartIds.contains(attachment.partId) {
                        attachment.messageId = id
                        try attachment.update(db)
                    }
                    _ = try Message.deleteOne(db, key: duplicateId)
                }
                targetUid = newUid
            } else {
                let conflictExists = try Message
                    .filter(
                        Column("mailboxId") == toMailboxId
                            && Column("uid") == message.uid
                            && Column("id") != id
                    )
                    .fetchCount(db) > 0
                if conflictExists {
                    let maxUid: UInt32? = try UInt32.fetchOne(
                        db,
                        sql: "SELECT MAX(uid) FROM messages WHERE mailboxId = ?",
                        arguments: [toMailboxId]
                    )
                    if let currentMax = maxUid, currentMax < UInt32.max {
                        targetUid = currentMax + 1
                    } else {
                        let usedUids = Set(try UInt32.fetchAll(
                            db,
                            sql: "SELECT uid FROM messages WHERE mailboxId = ?",
                            arguments: [toMailboxId]
                        ))
                        var candidate: UInt32 = 1
                        while usedUids.contains(candidate), candidate < UInt32.max {
                            candidate += 1
                        }
                        targetUid = candidate
                    }
                } else {
                    targetUid = message.uid
                }
            }

            message.mailboxId = toMailboxId
            message.uid = targetUid
            try message.update(db)
        }
    }

    public func deleteMessage(id: Int64) async throws {
        try await dbWriter.write { db in
            _ = try Message.deleteOne(db, key: id)
        }
    }

    private static let defaultSearchLimit = 200

    public func search(query: String, accountId: UUID?) async throws -> [Message] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed) else {
            return []
        }

        let limit = Self.defaultSearchLimit
        return try await dbWriter.read { db in
            if let accountId {
                return try Message.fetchAll(
                    db,
                    sql: """
                    SELECT messages.*
                    FROM messages
                    JOIN messages_fts ON messages_fts.rowid = messages.id
                    WHERE messages_fts MATCH ? AND messages.accountId = ?
                    ORDER BY messages.date DESC, messages.uid DESC
                    LIMIT ?
                    """,
                    arguments: [pattern, accountId, limit]
                )
            } else {
                return try Message.fetchAll(
                    db,
                    sql: """
                    SELECT messages.*
                    FROM messages
                    JOIN messages_fts ON messages_fts.rowid = messages.id
                    WHERE messages_fts MATCH ?
                    ORDER BY messages.date DESC, messages.uid DESC
                    LIMIT ?
                    """,
                    arguments: [pattern, limit]
                )
            }
        }
    }

    public func observeMessages(scope: MailboxScope) -> AsyncThrowingStream<[Message], Error> {
        observe { db in
            switch scope {
            case .unifiedInbox:
                return try Message.fetchAll(
                    db,
                    sql: """
                    SELECT messages.*
                    FROM messages
                    JOIN mailboxes ON mailboxes.id = messages.mailboxId
                    WHERE mailboxes.role = ?
                    ORDER BY messages.date DESC, messages.uid DESC
                    """,
                    arguments: [MailboxRole.inbox.rawValue]
                )

            case .mailbox(let mailboxId):
                return try Message
                    .filter(Column("mailboxId") == mailboxId)
                    .order(Column("date").desc, Column("uid").desc)
                    .fetchAll(db)

            case .accountInbox(let accountId):
                return try Message.fetchAll(
                    db,
                    sql: """
                    SELECT messages.*
                    FROM messages
                    JOIN mailboxes ON mailboxes.id = messages.mailboxId
                    WHERE mailboxes.accountId = ? AND mailboxes.role = ?
                    ORDER BY messages.date DESC, messages.uid DESC
                    """,
                    arguments: [accountId, MailboxRole.inbox.rawValue]
                )
            }
        }
    }

    // MARK: - Drafts

    public func saveDraft(_ draft: Draft) async throws -> Draft {
        try await dbWriter.write { db in
            var draft = draft
            if let id = draft.id, try Draft.exists(db, key: id) {
                try draft.update(db)
            } else {
                try draft.insert(db)
            }
            return draft
        }
    }

    public func deleteDraft(id: Int64) async throws {
        try await dbWriter.write { db in
            _ = try Draft.deleteOne(db, key: id)
        }
    }

    public func fetchDrafts(accountId: UUID?) async throws -> [Draft] {
        try await dbWriter.read { db in
            var request = Draft.all()
            if let accountId {
                request = request.filter(Column("accountId") == accountId)
            }
            return try request
                .order(Column("updatedAt").desc)
                .fetchAll(db)
        }
    }

    // MARK: - Helpers

    private func observe<T: Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> T
    ) -> AsyncThrowingStream<T, Error> {
        let dbWriter = self.dbWriter
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                let observation = ValueObservation.tracking(fetch)
                do {
                    for try await value in observation.values(in: dbWriter) {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
