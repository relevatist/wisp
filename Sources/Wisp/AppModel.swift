import Foundation
import Observation
import WispCore

enum SidebarSelection: Hashable, Sendable {
    case unifiedInbox
    case mailbox(Mailbox)

    static func == (lhs: SidebarSelection, rhs: SidebarSelection) -> Bool {
        switch (lhs, rhs) {
        case (.unifiedInbox, .unifiedInbox):
            return true
        case (.mailbox(let a), .mailbox(let b)):
            if let aId = a.id, let bId = b.id {
                return aId == bId
            }
            return a.accountId == b.accountId && a.imapName == b.imapName
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .unifiedInbox:
            hasher.combine(0)
        case .mailbox(let mailbox):
            hasher.combine(1)
            if let id = mailbox.id {
                hasher.combine(id)
            } else {
                hasher.combine(mailbox.accountId)
                hasher.combine(mailbox.imapName)
            }
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let mailStore: any MailStore
    let secretStore: any SecretStore
    let accountService: AccountService
    let syncEngine: SyncEngine
    let contentLoader: MessageContentLoader

    private(set) var accounts: [Account] = []
    private(set) var mailboxes: [Mailbox] = []
    private(set) var syncStatus = SyncStatus()
    private(set) var startupError: String?

    var sidebarSelection: SidebarSelection = .unifiedInbox {
        didSet {
            guard sidebarSelection != oldValue else { return }
            selectedMessageId = nil
            restartMessageObservation()
            if isSearchActive {
                triggerSearch()
            }
        }
    }

    var searchQuery: String = "" {
        didSet {
            guard searchQuery != oldValue else { return }
            triggerSearch()
        }
    }

    var selectedMessageId: Int64? = nil {
        didSet {
            guard selectedMessageId != oldValue else { return }
            allowRemoteContentForSelectedMessage = false
            loadedMessage = nil
            selectedMessageHasRemoteResources = false
            selectedMessageAttachments = []
            bodyLoadError = nil
            attachmentError = nil
            bodyLoadTask?.cancel()
            bodyLoadTask = nil
            isLoadingBody = false

            if selectedMessageId != nil {
                if let cachedHTML = selectedMessage?.htmlBody, !cachedHTML.isEmpty {
                    selectedMessageHasRemoteResources = HTMLSanitizer.containsRemoteResources(cachedHTML)
                }
                loadSelectedMessageBody()
            }
        }
    }

    var allowRemoteContentForSelectedMessage: Bool = false

    private(set) var folderMessages: [Message] = []
    private(set) var searchResults: [Message] = []
    private(set) var isSearching: Bool = false
    private(set) var searchError: String?

    private(set) var loadedMessage: Message?
    private(set) var selectedMessageHasRemoteResources: Bool = false
    private(set) var selectedMessageAttachments: [Attachment] = []
    private(set) var isLoadingBody: Bool = false
    private(set) var bodyLoadError: String?

    private(set) var loadingAttachmentIds: Set<Int64> = []
    private(set) var attachmentError: String?

    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var messagesObservationTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var bodyLoadTask: Task<Void, Never>?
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
        let engine = SyncEngine(mailStore: store, secretStore: secrets)
        self.mailStore = store
        self.secretStore = secrets
        self.accountService = AccountService(mailStore: store, secretStore: secrets)
        self.syncEngine = engine
        self.contentLoader = MessageContentLoader(mailStore: store, syncEngine: engine)
        self.startupError = initError
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        let accountsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await updated in self.accountService.observeAccounts() {
                    let previousIds = Set(self.accounts.map(\.id))
                    let updatedIds = Set(updated.map(\.id))
                    self.accounts = updated
                    if updated.isEmpty {
                        self.searchResults = []
                        self.selectedMessageId = nil
                    } else if previousIds != updatedIds {
                        if let selected = self.selectedMessage, !updatedIds.contains(selected.accountId) {
                            self.selectedMessageId = nil
                        }
                        if self.isSearchActive {
                            self.triggerSearch()
                        }
                    }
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
                    if case .mailbox(let selected) = self.sidebarSelection {
                        let stillExists = updated.contains {
                            if let selectedId = selected.id, let candidateId = $0.id {
                                return selectedId == candidateId
                            }
                            return $0.accountId == selected.accountId && $0.imapName == selected.imapName
                        }
                        if !stillExists {
                            self.sidebarSelection = .unifiedInbox
                        }
                    }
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
        restartMessageObservation()
    }

    func stop() {
        for task in observationTasks {
            task.cancel()
        }
        observationTasks.removeAll()
        messagesObservationTask?.cancel()
        messagesObservationTask = nil
        searchTask?.cancel()
        searchTask = nil
        bodyLoadTask?.cancel()
        bodyLoadTask = nil
        hasStarted = false
        let engine = syncEngine
        Task {
            await engine.stopPolling()
        }
    }

    // MARK: - Sync & Accounts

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

    // MARK: - Selection, Messages, Search

    var isSearchActive: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var displayedMessages: [Message] {
        isSearchActive ? searchResults : folderMessages
    }

    var selectedMessage: Message? {
        guard let selectedMessageId else { return nil }
        if let loadedMessage, loadedMessage.id == selectedMessageId {
            return loadedMessage
        }
        return displayedMessages.first { $0.id == selectedMessageId }
    }

    var activeMailboxScope: MailboxScope? {
        switch sidebarSelection {
        case .unifiedInbox:
            return .unifiedInbox
        case .mailbox(let mailbox):
            guard let id = mailbox.id else { return nil }
            return .mailbox(id)
        }
    }

    var activeSearchAccountId: UUID? {
        switch sidebarSelection {
        case .unifiedInbox:
            return nil
        case .mailbox(let mailbox):
            return mailbox.accountId
        }
    }

    var currentListTitle: String {
        switch sidebarSelection {
        case .unifiedInbox:
            return "Unified Inbox"
        case .mailbox(let mailbox):
            return mailboxDisplayName(mailbox)
        }
    }

    func mailboxDisplayName(_ mailbox: Mailbox) -> String {
        switch mailbox.role {
        case .inbox: return "Inbox"
        case .sent: return "Sent"
        case .archive: return "Archive"
        case .trash: return "Trash"
        case .drafts: return "Drafts"
        case .junk: return "Junk"
        case .custom: return mailbox.imapName
        }
    }

    func clearSearch() {
        searchQuery = ""
    }

    func retryLoadSelectedMessage() {
        guard selectedMessageId != nil else { return }
        loadSelectedMessageBody()
    }

    func fetchAttachmentURL(_ attachment: Attachment) async -> URL? {
        guard let attachmentId = attachment.id,
              let message = selectedMessage,
              let messageId = message.id else {
            return nil
        }

        attachmentError = nil
        loadingAttachmentIds.insert(attachmentId)
        defer { loadingAttachmentIds.remove(attachmentId) }

        let loader = contentLoader
        do {
            let url = try await loader.loadAttachment(attachment, message: message)
            if self.selectedMessageId == messageId,
               let idx = selectedMessageAttachments.firstIndex(where: { $0.id == attachmentId }) {
                selectedMessageAttachments[idx].localPath = url.path
            }
            return url
        } catch {
            if self.selectedMessageId == messageId {
                attachmentError = "Could not load \(attachment.filename): \(error.localizedDescription)"
            }
            return nil
        }
    }

    func reportAttachmentError(_ message: String) {
        attachmentError = message
    }

    func dismissAttachmentError() {
        attachmentError = nil
    }

    // MARK: - Private Observation & Loading

    private func restartMessageObservation() {
        messagesObservationTask?.cancel()
        messagesObservationTask = nil

        guard let scope = activeMailboxScope else {
            folderMessages = []
            return
        }

        let store = mailStore
        messagesObservationTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await updated in store.observeMessages(scope: scope) {
                    if Task.isCancelled { return }
                    self.folderMessages = updated
                    if let selectedId = self.selectedMessageId {
                        if let updatedSelected = updated.first(where: { $0.id == selectedId }) {
                            if var currentLoaded = self.loadedMessage, currentLoaded.id == selectedId {
                                currentLoaded.isRead = updatedSelected.isRead
                                currentLoaded.isStarred = updatedSelected.isStarred
                                currentLoaded.hasAttachments = updatedSelected.hasAttachments
                                self.loadedMessage = currentLoaded
                            }
                        } else if !self.isSearchActive {
                            self.selectedMessageId = nil
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.startupError = "Failed to observe messages: \(error.localizedDescription)"
            }
        }
    }

    private func triggerSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchError = nil

        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }

        let accountId = activeSearchAccountId
        let store = mailStore
        isSearching = true

        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }

            do {
                let results = try await store.search(query: trimmed, accountId: accountId)
                guard !Task.isCancelled else { return }
                self.searchResults = results
                self.isSearching = false
                if let selectedId = self.selectedMessageId,
                   !results.contains(where: { $0.id == selectedId }) {
                    self.selectedMessageId = nil
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.searchResults = []
                self.isSearching = false
                self.searchError = "Search failed: \(error.localizedDescription)"
            }
        }
    }

    private func loadSelectedMessageBody() {
        guard let messageId = selectedMessageId,
              let message = displayedMessages.first(where: { $0.id == messageId }) ?? loadedMessage else {
            return
        }

        bodyLoadTask?.cancel()
        bodyLoadError = nil
        isLoadingBody = true

        let loader = contentLoader
        bodyLoadTask = Task { [weak self] in
            do {
                let (loaded, attachments) = try await loader.loadBody(for: message)
                guard let self, !Task.isCancelled, self.selectedMessageId == messageId else { return }
                self.loadedMessage = loaded
                if let html = loaded.htmlBody, !html.isEmpty {
                    self.selectedMessageHasRemoteResources = HTMLSanitizer.containsRemoteResources(html)
                } else {
                    self.selectedMessageHasRemoteResources = false
                }
                self.selectedMessageAttachments = attachments
                self.isLoadingBody = false
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.selectedMessageId == messageId else { return }
                self.isLoadingBody = false
                self.bodyLoadError = error.localizedDescription
            }
        }
    }

    // MARK: - Peripheral Status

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
