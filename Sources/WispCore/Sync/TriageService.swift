import Foundation

public enum TriageError: Error, LocalizedError, Sendable, Equatable {
    case missingMessageId
    case mailboxNotFound(Int64)
    case archiveMailboxNotFound(UUID)
    case invalidDestinationMailbox

    public var errorDescription: String? {
        switch self {
        case .missingMessageId:
            return "Message does not have a local database identifier."
        case .mailboxNotFound(let mailboxId):
            return "Mailbox \(mailboxId) could not be found."
        case .archiveMailboxNotFound:
            return "No Archive folder found for this account."
        case .invalidDestinationMailbox:
            return "Destination folder is invalid for this message."
        }
    }
}

public actor TriageService {
    public static let defaultRetryDelays: [Duration] = [
        .milliseconds(500),
        .milliseconds(1500),
        .milliseconds(3000),
    ]

    private struct InFlightMessageState {
        var pendingOperations: Int = 0
        var pendingMoves: Int = 0
        var liveLocation: (mailboxImapName: String, uid: UInt32)?
        var invalidated: Bool = false
    }

    private let mailStore: any MailStore
    private let syncEngine: SyncEngine
    private let retryDelays: [Duration]

    private var accountQueues: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var inFlightMessages: [Int64: InFlightMessageState] = [:]
    private var failureSubscribers: [UUID: AsyncStream<String>.Continuation] = [:]

    public init(
        mailStore: any MailStore,
        syncEngine: SyncEngine,
        retryDelays: [Duration] = TriageService.defaultRetryDelays
    ) {
        self.mailStore = mailStore
        self.syncEngine = syncEngine
        self.retryDelays = retryDelays
    }

    deinit {
        for entry in accountQueues.values {
            entry.task.cancel()
        }
        for continuation in failureSubscribers.values {
            continuation.finish()
        }
    }

    // MARK: - Failure Stream

    public func failureStream() -> AsyncStream<String> {
        let subscriberId = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            failureSubscribers[subscriberId] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeFailureSubscriber(subscriberId) }
            }
        }
    }

    private func removeFailureSubscriber(_ id: UUID) {
        failureSubscribers.removeValue(forKey: id)
    }

    private func publishFailure(_ message: String) {
        for continuation in failureSubscribers.values {
            continuation.yield(message)
        }
    }

    // MARK: - Queue Coordination

    public func waitForPendingMutations(accountId: UUID? = nil) async {
        if let accountId {
            while let entry = accountQueues[accountId] {
                await entry.task.value
                if accountQueues[accountId]?.id == entry.id {
                    break
                }
            }
        } else {
            while true {
                let snapshot = accountQueues
                if snapshot.isEmpty { break }
                for (_, entry) in snapshot {
                    await entry.task.value
                }
                let unchanged = snapshot.allSatisfy { accountQueues[$0.key]?.id == $0.value.id }
                if unchanged { break }
            }
        }
    }

    // MARK: - Optimistic Triage Actions

    public func archive(message: Message) async throws {
        guard let messageId = message.id else {
            throw TriageError.missingMessageId
        }
        let stored = try await mailStore.fetchMessage(id: messageId) ?? message
        let mailboxes = try await mailStore.fetchMailboxes(accountId: stored.accountId)
        guard let archiveMailbox = Mailbox.sortedByPriority(mailboxes).first(where: { $0.role == .archive }) else {
            throw TriageError.archiveMailboxNotFound(stored.accountId)
        }
        try await performMove(
            stored: stored,
            messageId: messageId,
            mailboxes: mailboxes,
            destinationMailbox: archiveMailbox,
            actionDescription: "archive message"
        )
    }

    public func trash(message: Message) async throws {
        guard let messageId = message.id else {
            throw TriageError.missingMessageId
        }
        let stored = try await mailStore.fetchMessage(id: messageId) ?? message
        let mailboxes = try await mailStore.fetchMailboxes(accountId: stored.accountId)

        if let trashMailbox = Mailbox.sortedByPriority(mailboxes).first(where: { $0.role == .trash }),
           let trashId = trashMailbox.id,
           stored.mailboxId != trashId {
            try await performMove(
                stored: stored,
                messageId: messageId,
                mailboxes: mailboxes,
                destinationMailbox: trashMailbox,
                actionDescription: "move message to Trash"
            )
            return
        }

        guard let sourceMailbox = mailboxes.first(where: { $0.id == stored.mailboxId }) else {
            throw TriageError.mailboxNotFound(stored.mailboxId)
        }

        let originalAttachments = try await mailStore.fetchAttachments(messageId: messageId)
        try await mailStore.deleteMessage(id: messageId)

        let accountId = stored.accountId
        let sourceImapName = sourceMailbox.imapName
        let uid = stored.uid

        registerOperation(for: messageId, isMove: false)
        enqueue(accountId: accountId) { [weak self] in
            guard let self else { return }
            guard let target = await self.resolveTargetLocation(
                for: messageId,
                fallbackMailbox: sourceImapName,
                fallbackUid: uid
            ) else {
                await self.completeOperation(for: messageId, isMove: false)
                return
            }

            let deleted = await self.executeWithRetry(
                accountId: accountId,
                actionDescription: "delete message",
                operation: { client in
                    try await client.delete(mailbox: target.mailboxImapName, uids: [target.uid])
                    return true
                },
                revert: { [mailStore] in
                    try? await mailStore.upsertMessages([stored])
                    if !originalAttachments.isEmpty {
                        let restoredId: Int64?
                        if let byId = try? await mailStore.fetchMessage(id: messageId),
                           byId.mailboxId == stored.mailboxId,
                           byId.uid == stored.uid,
                           let id = byId.id {
                            restoredId = id
                        } else {
                            var foundId: Int64?
                            do {
                                for try await messages in mailStore.observeMessages(scope: .mailbox(stored.mailboxId)) {
                                    foundId = messages.first(where: { $0.uid == stored.uid })?.id
                                    break
                                }
                            } catch {
                                foundId = nil
                            }
                            restoredId = foundId
                        }

                        guard let restoredId else { return }
                        let restoredAttachments = originalAttachments.map { attachment in
                            Attachment(
                                id: nil,
                                messageId: restoredId,
                                partId: attachment.partId,
                                filename: attachment.filename,
                                mimeType: attachment.mimeType,
                                sizeBytes: attachment.sizeBytes,
                                localPath: attachment.localPath
                            )
                        }
                        try? await mailStore.saveBody(
                            messageId: restoredId,
                            plain: stored.plainBody,
                            html: stored.htmlBody,
                            attachments: restoredAttachments
                        )
                    }
                }
            )
            if deleted == true {
                await self.invalidateInFlightMessage(messageId)
            }
            await self.completeOperation(for: messageId, isMove: false)
        }
    }

    public func setRead(message: Message, isRead: Bool) async throws {
        guard let messageId = message.id else {
            throw TriageError.missingMessageId
        }
        let stored = try await mailStore.fetchMessage(id: messageId) ?? message
        guard stored.isRead != isRead else { return }

        let mailboxes = try await mailStore.fetchMailboxes(accountId: stored.accountId)
        guard let sourceMailbox = mailboxes.first(where: { $0.id == stored.mailboxId }) else {
            throw TriageError.mailboxNotFound(stored.mailboxId)
        }

        let previousIsRead = stored.isRead
        try await mailStore.updateMessageFlags(id: messageId, isRead: isRead, isStarred: nil)

        let accountId = stored.accountId
        let sourceImapName = sourceMailbox.imapName
        let uid = stored.uid
        let addFlags: MessageFlags = isRead ? [.seen] : []
        let removeFlags: MessageFlags = isRead ? [] : [.seen]
        let description = isRead ? "mark message as read" : "mark message as unread"

        registerOperation(for: messageId, isMove: false)
        enqueue(accountId: accountId) { [weak self] in
            guard let self else { return }
            guard let target = await self.resolveTargetLocation(
                for: messageId,
                fallbackMailbox: sourceImapName,
                fallbackUid: uid
            ) else {
                try? await self.mailStore.updateMessageFlags(
                    id: messageId,
                    isRead: previousIsRead,
                    isStarred: nil
                )
                await self.completeOperation(for: messageId, isMove: false)
                return
            }

            _ = await self.executeWithRetry(
                accountId: accountId,
                actionDescription: description,
                operation: { client in
                    try await client.storeFlags(
                        mailbox: target.mailboxImapName,
                        uids: [target.uid],
                        add: addFlags,
                        remove: removeFlags
                    )
                },
                revert: { [mailStore] in
                    try? await mailStore.updateMessageFlags(
                        id: messageId,
                        isRead: previousIsRead,
                        isStarred: nil
                    )
                }
            )
            await self.completeOperation(for: messageId, isMove: false)
        }
    }

    public func setStarred(message: Message, isStarred: Bool) async throws {
        guard let messageId = message.id else {
            throw TriageError.missingMessageId
        }
        let stored = try await mailStore.fetchMessage(id: messageId) ?? message
        guard stored.isStarred != isStarred else { return }

        let mailboxes = try await mailStore.fetchMailboxes(accountId: stored.accountId)
        guard let sourceMailbox = mailboxes.first(where: { $0.id == stored.mailboxId }) else {
            throw TriageError.mailboxNotFound(stored.mailboxId)
        }

        let previousIsStarred = stored.isStarred
        try await mailStore.updateMessageFlags(id: messageId, isRead: nil, isStarred: isStarred)

        let accountId = stored.accountId
        let sourceImapName = sourceMailbox.imapName
        let uid = stored.uid
        let addFlags: MessageFlags = isStarred ? [.flagged] : []
        let removeFlags: MessageFlags = isStarred ? [] : [.flagged]
        let description = isStarred ? "star message" : "unstar message"

        registerOperation(for: messageId, isMove: false)
        enqueue(accountId: accountId) { [weak self] in
            guard let self else { return }
            guard let target = await self.resolveTargetLocation(
                for: messageId,
                fallbackMailbox: sourceImapName,
                fallbackUid: uid
            ) else {
                try? await self.mailStore.updateMessageFlags(
                    id: messageId,
                    isRead: nil,
                    isStarred: previousIsStarred
                )
                await self.completeOperation(for: messageId, isMove: false)
                return
            }

            _ = await self.executeWithRetry(
                accountId: accountId,
                actionDescription: description,
                operation: { client in
                    try await client.storeFlags(
                        mailbox: target.mailboxImapName,
                        uids: [target.uid],
                        add: addFlags,
                        remove: removeFlags
                    )
                },
                revert: { [mailStore] in
                    try? await mailStore.updateMessageFlags(
                        id: messageId,
                        isRead: nil,
                        isStarred: previousIsStarred
                    )
                }
            )
            await self.completeOperation(for: messageId, isMove: false)
        }
    }

    public func move(message: Message, to destinationMailbox: Mailbox) async throws {
        guard let messageId = message.id else {
            throw TriageError.missingMessageId
        }
        let stored = try await mailStore.fetchMessage(id: messageId) ?? message
        let mailboxes = try await mailStore.fetchMailboxes(accountId: stored.accountId)
        try await performMove(
            stored: stored,
            messageId: messageId,
            mailboxes: mailboxes,
            destinationMailbox: destinationMailbox,
            actionDescription: "move message to \(destinationMailbox.imapName)"
        )
    }

    // MARK: - Private Helpers

    private func performMove(
        stored: Message,
        messageId: Int64,
        mailboxes: [Mailbox],
        destinationMailbox: Mailbox,
        actionDescription: String
    ) async throws {
        guard let destinationId = destinationMailbox.id,
              destinationMailbox.accountId == stored.accountId else {
            throw TriageError.invalidDestinationMailbox
        }
        guard stored.mailboxId != destinationId else { return }

        guard let sourceMailbox = mailboxes.first(where: { $0.id == stored.mailboxId }) else {
            throw TriageError.mailboxNotFound(stored.mailboxId)
        }

        let originalMailboxId = stored.mailboxId
        let originalUid = stored.uid
        try await mailStore.moveMessage(id: messageId, toMailboxId: destinationId, newUid: nil)

        let accountId = stored.accountId
        let sourceImapName = sourceMailbox.imapName
        let destinationImapName = destinationMailbox.imapName

        registerOperation(for: messageId, isMove: true)
        enqueue(accountId: accountId) { [weak self] in
            guard let self else { return }
            guard let target = await self.resolveTargetLocation(
                for: messageId,
                fallbackMailbox: sourceImapName,
                fallbackUid: originalUid
            ) else {
                await self.completeOperation(for: messageId, isMove: true)
                return
            }

            let uidMapping = await self.executeWithRetry(
                accountId: accountId,
                actionDescription: actionDescription,
                operation: { client in
                    try await client.moveWithUIDMapping(
                        mailbox: target.mailboxImapName,
                        uids: [target.uid],
                        to: destinationImapName
                    )
                },
                revert: { [mailStore] in
                    try? await mailStore.moveMessage(
                        id: messageId,
                        toMailboxId: originalMailboxId,
                        newUid: originalUid
                    )
                }
            )

            guard let uidMapping else {
                await self.invalidateInFlightMessage(messageId)
                await self.completeOperation(for: messageId, isMove: true)
                return
            }

            if let mappedUid = uidMapping[target.uid] {
                await self.updateLiveLocation(
                    for: messageId,
                    mailboxImapName: destinationImapName,
                    uid: mappedUid
                )
                if await self.isLatestPendingMove(for: messageId) {
                    try? await self.mailStore.moveMessage(
                        id: messageId,
                        toMailboxId: destinationId,
                        newUid: mappedUid
                    )
                }
            } else {
                await self.invalidateInFlightMessage(messageId)
                try? await self.mailStore.deleteMessage(id: messageId)
                let engine = self.syncEngine
                Task {
                    await engine.refreshAccount(id: accountId)
                }
            }
            await self.completeOperation(for: messageId, isMove: true)
        }
    }

    private func registerOperation(for messageId: Int64, isMove: Bool) {
        var state = inFlightMessages[messageId] ?? InFlightMessageState()
        if state.pendingOperations == 0 {
            state.liveLocation = nil
            state.invalidated = false
        }
        state.pendingOperations += 1
        if isMove {
            state.pendingMoves += 1
        }
        inFlightMessages[messageId] = state
    }

    private func resolveTargetLocation(
        for messageId: Int64,
        fallbackMailbox: String,
        fallbackUid: UInt32
    ) -> (mailboxImapName: String, uid: UInt32)? {
        if let state = inFlightMessages[messageId] {
            if state.invalidated {
                return nil
            }
            if let live = state.liveLocation {
                return live
            }
        }
        return (fallbackMailbox, fallbackUid)
    }

    private func updateLiveLocation(for messageId: Int64, mailboxImapName: String, uid: UInt32) {
        guard var state = inFlightMessages[messageId] else { return }
        state.liveLocation = (mailboxImapName, uid)
        inFlightMessages[messageId] = state
    }

    private func isLatestPendingMove(for messageId: Int64) -> Bool {
        (inFlightMessages[messageId]?.pendingMoves ?? 0) <= 1
    }

    private func invalidateInFlightMessage(_ messageId: Int64) {
        guard var state = inFlightMessages[messageId] else { return }
        state.invalidated = true
        inFlightMessages[messageId] = state
    }

    private func completeOperation(for messageId: Int64, isMove: Bool) {
        guard var state = inFlightMessages[messageId] else { return }
        state.pendingOperations = max(0, state.pendingOperations - 1)
        if isMove {
            state.pendingMoves = max(0, state.pendingMoves - 1)
        }
        if state.pendingOperations == 0 {
            inFlightMessages.removeValue(forKey: messageId)
        } else {
            inFlightMessages[messageId] = state
        }
    }

    private func enqueue(accountId: UUID, work: @escaping @Sendable () async -> Void) {
        let previousTask = accountQueues[accountId]?.task
        let entryId = UUID()
        let nextTask = Task { [weak self] in
            if let previousTask {
                await previousTask.value
            }
            await work()
            await self?.clearQueueEntryIfCurrent(accountId: accountId, id: entryId)
        }
        accountQueues[accountId] = (id: entryId, task: nextTask)
    }

    private func clearQueueEntryIfCurrent(accountId: UUID, id: UUID) {
        if accountQueues[accountId]?.id == id {
            accountQueues.removeValue(forKey: accountId)
        }
    }

    private func executeWithRetry<T: Sendable>(
        accountId: UUID,
        actionDescription: String,
        operation: @escaping @Sendable (any IMAPClient) async throws -> T,
        revert: @Sendable () async -> Void
    ) async -> T? {
        let maxAttempts = retryDelays.count + 1
        var lastError: (any Error)?

        for attempt in 0..<maxAttempts {
            if Task.isCancelled { return nil }
            do {
                return try await syncEngine.runInteractive(accountId: accountId, operation: operation)
            } catch is CancellationError {
                return nil
            } catch {
                lastError = error
                WispLog.warning(.triage, "Attempt \(attempt + 1)/\(maxAttempts) failed to \(actionDescription): \(String(reflecting: error))")
                if attempt < retryDelays.count {
                    let delay = retryDelays[attempt]
                    if delay > .zero {
                        do {
                            try await Task.sleep(for: delay)
                        } catch {
                            return nil
                        }
                    }
                }
            }
        }

        await revert()
        let reason = lastError?.localizedDescription ?? "Unknown IMAP error"
        WispLog.error(.triage, "Reverted '\(actionDescription)' after \(maxAttempts) attempts: \(reason)")
        publishFailure("Could not \(actionDescription) (reverted): \(reason)")
        return nil
    }
}
