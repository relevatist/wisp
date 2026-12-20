import Foundation

public enum MessageContentError: Error, LocalizedError, Sendable, Equatable {
    case missingMessageId
    case missingAttachmentId
    case mailboxNotFound(Int64)
    case invalidAttachmentPath

    public var errorDescription: String? {
        switch self {
        case .missingMessageId:
            return "Message does not have a local database identifier."
        case .missingAttachmentId:
            return "Attachment does not have a local database identifier."
        case .mailboxNotFound(let mailboxId):
            return "Mailbox \(mailboxId) could not be found."
        case .invalidAttachmentPath:
            return "Could not construct a safe local path for attachment."
        }
    }
}

public actor MessageContentLoader {
    private let mailStore: any MailStore
    private let syncEngine: SyncEngine
    public let attachmentsDirectory: URL

    public static func defaultAttachmentsDirectory() -> URL {
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            return caches
                .appendingPathComponent("Wisp", isDirectory: true)
                .appendingPathComponent("attachments", isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("Wisp", isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    public init(
        mailStore: any MailStore,
        syncEngine: SyncEngine,
        attachmentsDirectory: URL? = nil
    ) {
        self.mailStore = mailStore
        self.syncEngine = syncEngine
        self.attachmentsDirectory = attachmentsDirectory ?? Self.defaultAttachmentsDirectory()
    }

    public func loadBody(for message: Message) async throws -> (message: Message, attachments: [Attachment]) {
        guard let messageId = message.id else {
            throw MessageContentError.missingMessageId
        }

        if message.plainBody != nil || message.htmlBody != nil {
            let attachments = try await mailStore.fetchAttachments(messageId: messageId)
            return (message, attachments)
        }

        if let stored = try await mailStore.fetchMessage(id: messageId),
           stored.plainBody != nil || stored.htmlBody != nil {
            let attachments = try await mailStore.fetchAttachments(messageId: messageId)
            return (stored, attachments)
        }

        let imapName = try await resolveIMAPMailboxName(
            accountId: message.accountId,
            mailboxId: message.mailboxId
        )
        let uid = message.uid

        let parsed: ParsedBody
        do {
            parsed = try await syncEngine.runInteractive(accountId: message.accountId) { client in
                try await client.fetchBody(mailbox: imapName, uid: uid)
            }
        } catch {
            WispLog.error(.imap, "Body fetch failed for \(imapName) uid=\(uid): \(String(reflecting: error))")
            throw error
        }

        let attachments = parsed.attachments.map { part in
            Attachment(
                messageId: messageId,
                partId: part.partId,
                filename: part.filename,
                mimeType: part.mimeType,
                sizeBytes: part.sizeBytes
            )
        }

        let plainToSave: String? = (parsed.plain == nil && parsed.html == nil) ? "" : parsed.plain

        try await mailStore.saveBody(
            messageId: messageId,
            plain: plainToSave,
            html: parsed.html,
            attachments: attachments
        )

        var refreshed = try await mailStore.fetchMessage(id: messageId) ?? message
        if refreshed.plainBody == nil && refreshed.htmlBody == nil {
            refreshed.plainBody = plainToSave
            refreshed.htmlBody = parsed.html
            refreshed.hasAttachments = !attachments.isEmpty
        }
        let savedAttachments = try await mailStore.fetchAttachments(messageId: messageId)
        return (refreshed, savedAttachments)
    }

    public func loadAttachment(_ attachment: Attachment, message: Message) async throws -> URL {
        guard let attachmentId = attachment.id else {
            throw MessageContentError.missingAttachmentId
        }
        guard let messageId = message.id else {
            throw MessageContentError.missingMessageId
        }

        if let localPath = attachment.localPath,
           !localPath.isEmpty,
           FileManager.default.fileExists(atPath: localPath) {
            return URL(fileURLWithPath: localPath)
        }

        let storedAttachments = try await mailStore.fetchAttachments(messageId: messageId)
        if let stored = storedAttachments.first(where: { $0.id == attachmentId }),
           let localPath = stored.localPath,
           !localPath.isEmpty,
           FileManager.default.fileExists(atPath: localPath) {
            return URL(fileURLWithPath: localPath)
        }

        let imapName = try await resolveIMAPMailboxName(
            accountId: message.accountId,
            mailboxId: message.mailboxId
        )
        let uid = message.uid
        let partId = attachment.partId

        let data = try await syncEngine.runInteractive(accountId: message.accountId) { client in
            try await client.fetchAttachment(mailbox: imapName, uid: uid, partId: partId)
        }

        let targetDir = attachmentsDirectory
            .appendingPathComponent(message.accountId.uuidString, isDirectory: true)
            .appendingPathComponent(String(messageId), isDirectory: true)

        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let cacheFilename = Self.makeCacheFilename(partId: partId, filename: attachment.filename)
        let destinationURL = targetDir.appendingPathComponent(cacheFilename, isDirectory: false)

        let standardizedDir = targetDir.standardizedFileURL.path
        let standardizedDest = destinationURL.standardizedFileURL.path
        guard standardizedDest.hasPrefix(standardizedDir + "/") else {
            throw MessageContentError.invalidAttachmentPath
        }

        try data.write(to: destinationURL, options: .atomic)
        try await mailStore.updateAttachmentLocalPath(id: attachmentId, localPath: destinationURL.path)
        return destinationURL
    }

    public static func sanitizeFilename(_ raw: String) -> String {
        let normalizedSlashes = raw.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = normalizedSlashes
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""

        let trimmedRaw = lastComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedLeadingDots = String(trimmedRaw.drop(while: { $0 == "." }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !strippedLeadingDots.isEmpty else {
            return "attachment"
        }

        let sanitized = sanitizePathSegment(strippedLeadingDots, fallback: "attachment")
        if sanitized.isEmpty || sanitized == "." || sanitized == ".." {
            return "attachment"
        }
        return sanitized
    }

    public static func makeCacheFilename(
        partId: String,
        filename: String,
        maxUTF8Bytes: Int = 255
    ) -> String {
        let rawPartId = sanitizePathSegment(partId, fallback: "part")
        let partIdLimit = max(1, min(64, maxUTF8Bytes - 16))
        let safePartId = truncateUTF8(rawPartId, maxBytes: partIdLimit)
        let prefix = "\(safePartId)-"
        let remainingBudget = max(1, maxUTF8Bytes - prefix.utf8.count)
        let safeFilename = sanitizeFilename(filename)

        if safeFilename.utf8.count <= remainingBudget {
            return prefix + safeFilename
        }

        if let dotIndex = safeFilename.lastIndex(of: "."), dotIndex > safeFilename.startIndex {
            let ext = String(safeFilename[dotIndex...])
            let extByteCount = ext.utf8.count
            if extByteCount <= min(32, remainingBudget - 1) {
                let base = String(safeFilename[..<dotIndex])
                let truncatedBase = truncateUTF8(base, maxBytes: remainingBudget - extByteCount)
                if !truncatedBase.isEmpty {
                    return prefix + truncatedBase + ext
                }
            }
        }

        return prefix + truncateUTF8(safeFilename, maxBytes: remainingBudget)
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes {
            return text
        }
        var result = ""
        var byteCount = 0
        for character in text {
            let charBytes = character.utf8.count
            if byteCount + charBytes > maxBytes {
                break
            }
            result.append(character)
            byteCount += charBytes
        }
        return result
    }

    private static func sanitizePathSegment(_ raw: String, fallback: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            }
            switch scalar {
            case "/", "\\", ":":
                result.append("_")
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        let cleaned = result
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private func resolveIMAPMailboxName(accountId: UUID, mailboxId: Int64) async throws -> String {
        let mailboxes = try await mailStore.fetchMailboxes(accountId: accountId)
        guard let mailbox = mailboxes.first(where: { $0.id == mailboxId }) else {
            throw MessageContentError.mailboxNotFound(mailboxId)
        }
        return mailbox.imapName
    }
}
