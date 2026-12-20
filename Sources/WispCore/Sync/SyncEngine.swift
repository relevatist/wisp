import Foundation

public struct SyncStatus: Sendable, Equatable {
    public var isSyncing: Bool
    public var lastSyncedAt: Date?
    public var statusMessage: String?
    public var lastError: String?

    public init(
        isSyncing: Bool = false,
        lastSyncedAt: Date? = nil,
        statusMessage: String? = nil,
        lastError: String? = nil
    ) {
        self.isSyncing = isSyncing
        self.lastSyncedAt = lastSyncedAt
        self.statusMessage = statusMessage
        self.lastError = lastError
    }
}

public enum SyncError: Error, LocalizedError, Sendable, Equatable {
    case accountNotFound(UUID)
    case missingPassword(accountName: String)

    public var errorDescription: String? {
        switch self {
        case .accountNotFound(let id):
            return "Account \(id.uuidString) not found."
        case .missingPassword(let accountName):
            return "No password stored in Keychain for \(accountName)."
        }
    }
}

/// Off-MainActor progressive IMAP sync engine.
/// Uses quiet periodic polling (default 5 minutes) plus manual refresh instead of IMAP IDLE to avoid
/// sleep/wake socket lifecycle complexity and keep background behavior calm.
public actor SyncEngine {
    public static let defaultInitialBatchSize = 200
    public static let defaultBackfillBatchSize = 500
    public static let defaultPollingInterval: Duration = .seconds(300)

    private let mailStore: any MailStore
    private let secretStore: any SecretStore
    private let imapClientFactory: IMAPClientFactory
    private let initialBatchSize: Int
    private let backfillBatchSize: Int

    private var cachedClients: [UUID: (config: IMAPAccountConfig, client: any IMAPClient)] = [:]
    private var activePhase1Tasks: [UUID: Task<Bool, Never>] = [:]
    private var activeBackfillTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var accountErrors: [UUID: String] = [:]
    private var activeInteractiveCount: Int = 0
    private var interactiveWaiters: [CheckedContinuation<Void, Never>] = []
    private var pollingTask: Task<Void, Never>?

    private var statusSubscribers: [UUID: AsyncStream<SyncStatus>.Continuation] = [:]
    public private(set) var currentStatus = SyncStatus()

    public init(
        mailStore: any MailStore,
        secretStore: any SecretStore,
        imapClientFactory: @escaping IMAPClientFactory = { NIOIMAPClient(config: $0) },
        initialBatchSize: Int = SyncEngine.defaultInitialBatchSize,
        backfillBatchSize: Int = SyncEngine.defaultBackfillBatchSize
    ) {
        self.mailStore = mailStore
        self.secretStore = secretStore
        self.imapClientFactory = imapClientFactory
        self.initialBatchSize = max(1, initialBatchSize)
        self.backfillBatchSize = max(1, backfillBatchSize)
    }

    deinit {
        pollingTask?.cancel()
        for task in activePhase1Tasks.values {
            task.cancel()
        }
        for entry in activeBackfillTasks.values {
            entry.task.cancel()
        }
        for continuation in statusSubscribers.values {
            continuation.finish()
        }
    }

    // MARK: - Status Stream

    public func statusStream() -> AsyncStream<SyncStatus> {
        let subscriberId = UUID()
        let snapshot = currentStatus
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            statusSubscribers[subscriberId] = continuation
            continuation.yield(snapshot)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStatusSubscriber(subscriberId) }
            }
        }
    }

    private func removeStatusSubscriber(_ id: UUID) {
        statusSubscribers.removeValue(forKey: id)
    }

    private func publishStatus(
        statusMessage: String? = nil,
        lastSyncedAt: Date? = nil,
        globalError: String? = nil
    ) {
        let resolvedError: String?
        if let globalError {
            resolvedError = globalError
        } else {
            let sortedErrors = accountErrors
                .sorted { $0.key.uuidString < $1.key.uuidString }
                .map(\.value)
            resolvedError = sortedErrors.isEmpty ? nil : sortedErrors.joined(separator: " | ")
        }

        let status = SyncStatus(
            isSyncing: !activePhase1Tasks.isEmpty,
            lastSyncedAt: lastSyncedAt ?? currentStatus.lastSyncedAt,
            statusMessage: statusMessage,
            lastError: resolvedError
        )
        currentStatus = status
        for continuation in statusSubscribers.values {
            continuation.yield(status)
        }
    }

    // MARK: - Polling & Lifecycle

    public func startPolling(interval: Duration = SyncEngine.defaultPollingInterval) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                await self.refreshAll()
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        for entry in activeBackfillTasks.values {
            entry.task.cancel()
        }
        activeBackfillTasks.removeAll()
    }

    public func disconnectAccount(id: UUID) async {
        activePhase1Tasks.removeValue(forKey: id)?.cancel()
        activeBackfillTasks.removeValue(forKey: id)?.task.cancel()
        accountErrors.removeValue(forKey: id)

        if let old = cachedClients.removeValue(forKey: id)?.client {
            await old.disconnect()
        }

        publishStatus(statusMessage: activePhase1Tasks.isEmpty ? nil : currentStatus.statusMessage)
    }

    // MARK: - Backfill Coordination

    public func waitForBackfill(accountId: UUID) async {
        while let entry = activeBackfillTasks[accountId] {
            await entry.task.value
            if activeBackfillTasks[accountId]?.id == entry.id {
                break
            }
        }
    }

    public func waitForAllBackfills() async {
        let accountIds = Array(activeBackfillTasks.keys)
        for accountId in accountIds {
            await waitForBackfill(accountId: accountId)
        }
    }

    // MARK: - Interactive Work

    public func runInteractive<T: Sendable>(
        accountId: UUID,
        operation: @Sendable (any IMAPClient) async throws -> T
    ) async throws -> T {
        activeInteractiveCount += 1
        defer {
            activeInteractiveCount -= 1
            if activeInteractiveCount == 0 {
                let waiters = interactiveWaiters
                interactiveWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }

        let accounts = try await mailStore.fetchAccounts()
        guard let account = accounts.first(where: { $0.id == accountId }) else {
            throw SyncError.accountNotFound(accountId)
        }
        let client = try await client(for: account)
        return try await operation(client)
    }

    private func waitForInteractiveWork() async {
        while activeInteractiveCount > 0 {
            await withCheckedContinuation { continuation in
                interactiveWaiters.append(continuation)
            }
        }
    }

    // MARK: - Refresh

    public func refreshAll() async {
        let accounts: [Account]
        do {
            accounts = try await mailStore.fetchAccounts()
        } catch {
            publishStatus(statusMessage: nil, globalError: error.localizedDescription)
            return
        }

        let validAccountIds = Set(accounts.map(\.id))
        accountErrors = accountErrors.filter { validAccountIds.contains($0.key) }

        guard !accounts.isEmpty else {
            publishStatus(statusMessage: nil)
            return
        }

        var tasksToAwait: [(UUID, Task<Bool, Never>)] = []
        for account in accounts {
            if activePhase1Tasks[account.id] != nil {
                continue
            }
            let task = Task<Bool, Never> {
                await self.runPhase1(account: account)
            }
            activePhase1Tasks[account.id] = task
            tasksToAwait.append((account.id, task))
        }

        guard !tasksToAwait.isEmpty else {
            return
        }

        publishStatus(statusMessage: "Syncing...")

        var succeededCount = 0
        await withTaskGroup(of: (UUID, Bool).self) { group in
            for (accountId, task) in tasksToAwait {
                group.addTask {
                    let succeeded = await task.value
                    return (accountId, succeeded)
                }
            }

            for await (accountId, succeeded) in group {
                if let stored = activePhase1Tasks[accountId],
                   tasksToAwait.contains(where: { $0.0 == accountId && $0.1 == stored }) {
                    activePhase1Tasks.removeValue(forKey: accountId)
                }
                if succeeded {
                    succeededCount += 1
                }
            }
        }

        publishStatus(
            statusMessage: activePhase1Tasks.isEmpty ? nil : currentStatus.statusMessage,
            lastSyncedAt: succeededCount > 0 ? Date() : nil
        )
    }

    public func refreshAccount(id: UUID) async {
        if activePhase1Tasks[id] != nil {
            return
        }

        let accounts: [Account]
        do {
            accounts = try await mailStore.fetchAccounts()
        } catch {
            publishStatus(statusMessage: nil, globalError: error.localizedDescription)
            return
        }

        guard let account = accounts.first(where: { $0.id == id }) else {
            return
        }

        if activePhase1Tasks[id] != nil {
            return
        }

        let task = Task<Bool, Never> {
            await self.runPhase1(account: account)
        }
        activePhase1Tasks[id] = task
        publishStatus(statusMessage: "Syncing \(account.displayName)...")

        let succeeded = await task.value
        if activePhase1Tasks[id] == task {
            activePhase1Tasks.removeValue(forKey: id)
        }

        publishStatus(
            statusMessage: activePhase1Tasks.isEmpty ? nil : currentStatus.statusMessage,
            lastSyncedAt: succeeded ? Date() : nil
        )
    }

    // MARK: - Per-Account Sync Pipeline

    private func runPhase1(account: Account) async -> Bool {
        // Cancel any in-flight backfill for this account so Phase 1 and Phase 2 do not race on watermarks.
        activeBackfillTasks.removeValue(forKey: account.id)?.task.cancel()

        do {
            let client = try await client(for: account)
            let discoveredMailboxes = try await discoverMailboxes(account: account, client: client)
            let orderedMailboxes = Mailbox.sortedByPriority(discoveredMailboxes)

            var mailboxesForBackfill: [Mailbox] = []
            var mailboxErrors: [String] = []
            var anyMailboxSucceeded = orderedMailboxes.isEmpty

            for mailbox in orderedMailboxes {
                if Task.isCancelled { return false }
                do {
                    let updated = try await syncPhase1(account: account, client: client, mailbox: mailbox)
                    mailboxesForBackfill.append(updated)
                    anyMailboxSucceeded = true
                } catch is CancellationError {
                    return false
                } catch {
                    WispLog.error(.sync, "Phase 1 failed for \(account.displayName)/\(mailbox.imapName): \(String(reflecting: error))")
                    mailboxErrors.append("\(mailbox.imapName): \(error.localizedDescription)")
                }
            }

            if Task.isCancelled {
                return false
            }

            if mailboxErrors.isEmpty {
                accountErrors.removeValue(forKey: account.id)
            } else {
                accountErrors[account.id] = "\(account.displayName): \(mailboxErrors.joined(separator: "; "))"
            }

            let pendingBackfill = mailboxesForBackfill.filter { ($0.lowestSyncedUid ?? 1) > 1 }
            if !pendingBackfill.isEmpty {
                scheduleBackfill(account: account, client: client, mailboxes: pendingBackfill)
            }

            return anyMailboxSucceeded
        } catch is CancellationError {
            return false
        } catch {
            if !Task.isCancelled {
                WispLog.error(.sync, "Account sync failed for \(account.displayName): \(String(reflecting: error))")
                accountErrors[account.id] = "\(account.displayName): \(error.localizedDescription)"
            }
            return false
        }
    }

    private func scheduleBackfill(account: Account, client: any IMAPClient, mailboxes: [Mailbox]) {
        activeBackfillTasks.removeValue(forKey: account.id)?.task.cancel()

        let taskId = UUID()
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runBackfill(taskId: taskId, account: account, client: client, mailboxes: mailboxes)
        }
        activeBackfillTasks[account.id] = (id: taskId, task: task)
    }

    private func runBackfill(
        taskId: UUID,
        account: Account,
        client: any IMAPClient,
        mailboxes: [Mailbox]
    ) async {
        defer {
            if activeBackfillTasks[account.id]?.id == taskId {
                activeBackfillTasks.removeValue(forKey: account.id)
            }
        }

        var backfillErrors: [String] = []

        for mailbox in mailboxes {
            if Task.isCancelled { return }
            do {
                _ = try await syncPhase2Backfill(account: account, client: client, mailbox: mailbox)
            } catch is CancellationError {
                return
            } catch {
                WispLog.error(.sync, "Phase 2 backfill failed for \(account.displayName)/\(mailbox.imapName): \(String(reflecting: error))")
                backfillErrors.append("\(mailbox.imapName): \(error.localizedDescription)")
            }
        }

        if !Task.isCancelled && !backfillErrors.isEmpty {
            accountErrors[account.id] = "\(account.displayName): \(backfillErrors.joined(separator: "; "))"
            publishStatus(statusMessage: activePhase1Tasks.isEmpty ? nil : currentStatus.statusMessage)
        } else if !Task.isCancelled {
            WispLog.info(.sync, "Phase 2 backfill completed for \(account.displayName) (\(mailboxes.count) mailboxes)")
        }
    }

    private func discoverMailboxes(account: Account, client: any IMAPClient) async throws -> [Mailbox] {
        let remoteMailboxes = try await client.listMailboxes()
        let selectableRemotes = remoteMailboxes.filter { remote in
            !remote.attributes.contains { $0.caseInsensitiveCompare("\\Noselect") == .orderedSame }
        }

        let existingMailboxes = try await mailStore.fetchMailboxes(accountId: account.id)
        let existingByName = Dictionary(uniqueKeysWithValues: existingMailboxes.map { ($0.imapName, $0) })

        var toUpsert: [Mailbox] = []
        toUpsert.reserveCapacity(selectableRemotes.count)

        for remote in selectableRemotes {
            if var existing = existingByName[remote.imapName] {
                existing.role = remote.role
                toUpsert.append(existing)
            } else {
                toUpsert.append(Mailbox(
                    accountId: account.id,
                    imapName: remote.imapName,
                    role: remote.role
                ))
            }
        }

        try await mailStore.upsertMailboxes(toUpsert, accountId: account.id)

        let discoveredNames = Set(selectableRemotes.map(\.imapName))
        let staleMailboxIds = existingMailboxes
            .filter { !discoveredNames.contains($0.imapName) }
            .compactMap(\.id)
        if !staleMailboxIds.isEmpty {
            try await mailStore.deleteMailboxes(ids: staleMailboxIds)
        }

        let persisted = try await mailStore.fetchMailboxes(accountId: account.id)
        return persisted.filter { discoveredNames.contains($0.imapName) }
    }

    private func syncPhase1(
        account: Account,
        client: any IMAPClient,
        mailbox: Mailbox
    ) async throws -> Mailbox {
        guard let mailboxId = mailbox.id else {
            return mailbox
        }

        var mailbox = mailbox
        let status = try await client.mailboxStatus(mailbox: mailbox.imapName)
        var metadataChanged = false

        if let existingValidity = mailbox.uidValidity, existingValidity != status.uidValidity {
            WispLog.warning(.sync, "UIDVALIDITY changed for \(account.displayName)/\(mailbox.imapName): \(existingValidity) -> \(status.uidValidity); resetting local cache")
            try await mailStore.resetMailboxCache(mailboxId: mailboxId, uidValidity: status.uidValidity)
            mailbox.uidValidity = status.uidValidity
            mailbox.lastSyncedUid = 0
            mailbox.lowestSyncedUid = nil
        } else if mailbox.uidValidity == nil {
            mailbox.uidValidity = status.uidValidity
            metadataChanged = true
        }

        guard status.uidNext > 1 else {
            if metadataChanged {
                try await mailStore.upsertMailboxes([mailbox], accountId: account.id)
            }
            return mailbox
        }

        let highestUid = status.uidNext - 1

        if mailbox.lastSyncedUid == 0 {
            let lowerBound = UInt32(max(Int64(1), Int64(status.uidNext) - Int64(initialBatchSize)))
            let fetched = try await client.fetchEnvelopes(
                mailbox: mailbox.imapName,
                uidRange: lowerBound...highestUid
            )
            if fetched.uidValidity != status.uidValidity {
                try await mailStore.resetMailboxCache(mailboxId: mailboxId, uidValidity: fetched.uidValidity)
                mailbox.uidValidity = fetched.uidValidity
                mailbox.lastSyncedUid = 0
                mailbox.lowestSyncedUid = nil
                return mailbox
            }

            let messages = fetched.envelopes.map {
                Self.makeMessage(from: $0, accountId: account.id, mailboxId: mailboxId)
            }
            if !messages.isEmpty {
                try await mailStore.upsertMessages(messages)
            }

            mailbox.uidValidity = fetched.uidValidity
            mailbox.lastSyncedUid = highestUid
            mailbox.lowestSyncedUid = lowerBound
            try await mailStore.upsertMailboxes([mailbox], accountId: account.id)
        } else if highestUid > mailbox.lastSyncedUid {
            let lowerBound = mailbox.lastSyncedUid + 1
            let fetched = try await client.fetchEnvelopes(
                mailbox: mailbox.imapName,
                uidRange: lowerBound...highestUid
            )
            if let existingValidity = mailbox.uidValidity, fetched.uidValidity != existingValidity {
                try await mailStore.resetMailboxCache(mailboxId: mailboxId, uidValidity: fetched.uidValidity)
                mailbox.uidValidity = fetched.uidValidity
                mailbox.lastSyncedUid = 0
                mailbox.lowestSyncedUid = nil
                return mailbox
            }

            let messages = fetched.envelopes.map {
                Self.makeMessage(from: $0, accountId: account.id, mailboxId: mailboxId)
            }
            if !messages.isEmpty {
                try await mailStore.upsertMessages(messages)
            }

            mailbox.lastSyncedUid = highestUid
            if mailbox.lowestSyncedUid == nil {
                mailbox.lowestSyncedUid = lowerBound
            }
            try await mailStore.upsertMailboxes([mailbox], accountId: account.id)
        } else if metadataChanged {
            try await mailStore.upsertMailboxes([mailbox], accountId: account.id)
        }

        return mailbox
    }

    private func syncPhase2Backfill(
        account: Account,
        client: any IMAPClient,
        mailbox: Mailbox
    ) async throws -> Mailbox {
        guard let mailboxId = mailbox.id else {
            return mailbox
        }

        var mailbox = mailbox

        while let lowest = mailbox.lowestSyncedUid, lowest > 1 {
            if Task.isCancelled { break }
            await waitForInteractiveWork()
            if Task.isCancelled { break }

            let upperBound = lowest - 1
            let lowerBound = UInt32(max(Int64(1), Int64(lowest) - Int64(backfillBatchSize)))

            let fetched = try await client.fetchEnvelopes(
                mailbox: mailbox.imapName,
                uidRange: lowerBound...upperBound
            )
            if let existingValidity = mailbox.uidValidity, fetched.uidValidity != existingValidity {
                try await mailStore.resetMailboxCache(mailboxId: mailboxId, uidValidity: fetched.uidValidity)
                mailbox.uidValidity = fetched.uidValidity
                mailbox.lastSyncedUid = 0
                mailbox.lowestSyncedUid = nil
                break
            }

            let messages = fetched.envelopes.map {
                Self.makeMessage(from: $0, accountId: account.id, mailboxId: mailboxId)
            }
            if !messages.isEmpty {
                try await mailStore.upsertMessages(messages)
            }

            mailbox.lowestSyncedUid = lowerBound
            try await mailStore.upsertMailboxes([mailbox], accountId: account.id)
            await Task.yield()
        }

        return mailbox
    }

    // MARK: - Helpers

    private func client(for account: Account) async throws -> any IMAPClient {
        guard let password = try await secretStore.readPassword(forAccountId: account.id),
              !password.isEmpty else {
            throw SyncError.missingPassword(accountName: account.displayName)
        }

        let config = IMAPAccountConfig(account: account, password: password)
        if let cached = cachedClients[account.id], cached.config == config {
            return cached.client
        }

        if let old = cachedClients.removeValue(forKey: account.id)?.client {
            await old.disconnect()
        }

        let newClient = imapClientFactory(config)
        cachedClients[account.id] = (config, newClient)
        return newClient
    }

    private static func makeMessage(
        from envelope: RemoteEnvelope,
        accountId: UUID,
        mailboxId: Int64
    ) -> Message {
        Message(
            accountId: accountId,
            mailboxId: mailboxId,
            uid: envelope.uid,
            messageIdHeader: envelope.messageIdHeader,
            from: envelope.from,
            to: envelope.to,
            cc: envelope.cc,
            subject: envelope.subject,
            snippet: "",
            date: envelope.date,
            isRead: envelope.flags.contains(.seen),
            isStarred: envelope.flags.contains(.flagged),
            hasAttachments: envelope.hasAttachments
        )
    }
}
