import Foundation
import Observation
import WispCore

@MainActor
@Observable
final class AppModel {
    let mailStore: any MailStore
    let secretStore: any SecretStore
    let accountService: AccountService
    let syncEngine: SyncEngine

    private(set) var accounts: [Account] = []
    private(set) var mailboxes: [Mailbox] = []
    private(set) var syncStatus = SyncStatus()
    private(set) var startupError: String?

    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var hasStarted = false

    init() {
        let store: any MailStore
        var initError: String?
        do {
            store = try GRDBMailStore()
        } catch {
            initError = "Failed to open local mail database: \(error.localizedDescription)"
            do {
                store = try GRDBMailStore.inMemory()
            } catch {
                fatalError("Unable to initialize fallback in-memory mail store: \(error)")
            }
        }

        let secrets = KeychainSecretStore()
        self.mailStore = store
        self.secretStore = secrets
        self.accountService = AccountService(mailStore: store, secretStore: secrets)
        self.syncEngine = SyncEngine(mailStore: store, secretStore: secrets)
        self.startupError = initError
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        let accountsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await updated in self.accountService.observeAccounts() {
                    self.accounts = updated
                }
            } catch is CancellationError {
                return
            } catch {
                self.startupError = "Failed to observe accounts: \(error.localizedDescription)"
            }
        }

        let mailboxesTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await updated in self.mailStore.observeMailboxes() {
                    self.mailboxes = updated
                }
            } catch is CancellationError {
                return
            } catch {
                self.startupError = "Failed to observe mailboxes: \(error.localizedDescription)"
            }
        }

        let statusTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.syncEngine.statusStream()
            for await status in stream {
                self.syncStatus = status
            }
        }

        let pollingTask = Task { [weak self] in
            guard let self else { return }
            await self.syncEngine.startPolling(interval: SyncEngine.defaultPollingInterval)
            await self.syncEngine.refreshAll()
        }

        observationTasks = [accountsTask, mailboxesTask, statusTask, pollingTask]
    }

    func stop() {
        for task in observationTasks {
            task.cancel()
        }
        observationTasks.removeAll()
        hasStarted = false
        let engine = syncEngine
        Task {
            await engine.stopPolling()
        }
    }

    func refreshAll() {
        let engine = syncEngine
        Task {
            await engine.refreshAll()
        }
    }

    func refreshAccount(_ account: Account) {
        let engine = syncEngine
        let accountId = account.id
        Task {
            await engine.refreshAccount(id: accountId)
        }
    }

    func saveAccount(_ account: Account, password: String?) async throws {
        try await accountService.saveAccount(account, password: password)
        await syncEngine.disconnectAccount(id: account.id)
        refreshAccount(account)
    }

    func deleteAccount(_ account: Account) async throws {
        await syncEngine.disconnectAccount(id: account.id)
        try await accountService.deleteAccount(id: account.id)
    }

    func testConnection(account: Account, password: String) async throws {
        try await accountService.testConnection(account: account, password: password)
    }

    func readPassword(forAccountId accountId: UUID) async throws -> String? {
        try await accountService.readPassword(forAccountId: accountId)
    }

    func mailboxes(for accountId: UUID) -> [Mailbox] {
        Mailbox.sortedByPriority(mailboxes.filter { $0.accountId == accountId })
    }

    var peripheralErrorText: String? {
        if let startupError {
            return startupError
        }
        return syncStatus.lastError
    }

    var peripheralStatusText: String {
        if syncStatus.isSyncing {
            return syncStatus.statusMessage ?? "Syncing..."
        }
        if let lastSyncedAt = syncStatus.lastSyncedAt {
            return "Last synced \(lastSyncedAt.formatted(date: .omitted, time: .shortened))"
        }
        return accounts.isEmpty ? "No accounts configured" : "Idle"
    }
}
