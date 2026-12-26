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

enum ActiveSheet: Identifiable, Equatable, Sendable {
    case compose(UUID)
    case addAccount
    case manageAccounts
    case commandPalette
    case cheatsheet
    case moveToFolder

    var id: String {
        switch self {
        case .compose(let sessionId):
            return "compose-\(sessionId.uuidString)"
        case .addAccount:
            return "addAccount"
        case .manageAccounts:
            return "manageAccounts"
        case .commandPalette:
            return "commandPalette"
        case .cheatsheet:
            return "cheatsheet"
        case .moveToFolder:
            return "moveToFolder"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    #if DEBUG
    let isDemoMode: Bool
    #endif

    let mailStore: any MailStore
    let secretStore: any SecretStore
    let accountService: AccountService
    let syncEngine: SyncEngine
    let contentLoader: MessageContentLoader
    let triageService: TriageService
    let composeService: ComposeService
    let autoconfigService = MailAutoconfigService()

    private(set) var accounts: [Account] = []
    private(set) var mailboxes: [Mailbox] = []
    private(set) var drafts: [Draft] = []
    private(set) var syncStatus = SyncStatus()
    private(set) var startupError: String?
    private(set) var triageBannerMessage: String?

    private(set) var keymap: Keymap = .default
    private(set) var keymapConfigURL: URL = KeymapLoader.defaultConfigURL()
    private(set) var keymapWarnings: [String] = []
    private(set) var keymapBannerMessage: String?

    var activeSheet: ActiveSheet?
    @ObservationIgnored private var pendingSheet: ActiveSheet?
    @ObservationIgnored private var pendingSearchFocus = false

    var searchFocusTrigger: Int = 0
    var searchUnfocusTrigger: Int = 0
    var isSearchFieldFocused: Bool = false

    var isCommandPalettePresented: Bool {
        activeSheet == .commandPalette
    }

    var isCheatsheetPresented: Bool {
        activeSheet == .cheatsheet
    }

    var isMoveToFolderPresented: Bool {
        activeSheet == .moveToFolder
    }

    var hasBlockingSheetPresented: Bool {
        if activeDraft != nil {
            return true
        }
        switch activeSheet {
        case .compose, .addAccount, .manageAccounts:
            return true
        case .commandPalette, .cheatsheet, .moveToFolder, nil:
            return false
        }
    }

    func presentSheet(_ sheet: ActiveSheet) {
        pendingSearchFocus = false
        if activeSheet == sheet {
            return
        }
        if activeSheet != nil {
            pendingSheet = sheet
            activeSheet = nil
        } else {
            activeSheet = sheet
        }
    }

    func dismissActiveSheet() {
        pendingSheet = nil
        if case .compose = activeSheet, !isSendingDraft {
            activeDraft = nil
            composeSessionId = nil
        }
        activeSheet = nil
    }

    func handleSheetDismissed() {
        if let next = pendingSheet {
            pendingSheet = nil
            activeSheet = next
            return
        }
        if activeSheet == nil, activeDraft != nil, !isSendingDraft {
            activeDraft = nil
            composeSessionId = nil
        }
        if pendingSearchFocus {
            pendingSearchFocus = false
            searchFocusTrigger += 1
        }
    }

    var activeDraft: Draft?
    private(set) var composeSessionId: UUID?
    private(set) var isSendingDraft: Bool = false
    private(set) var composeError: String?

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
            autoMarkReadTask?.cancel()
            autoMarkReadTask = nil
            manuallyToggledReadMessageId = nil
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
    @ObservationIgnored private var autoMarkReadTask: Task<Void, Never>?
    @ObservationIgnored private var manuallyToggledReadMessageId: Int64?
    @ObservationIgnored private var hasStarted = false

    static let autoMarkReadDelay: Duration = .milliseconds(800)

    private struct Dependencies {
        let mailStore: any MailStore
        let secretStore: any SecretStore
        let accountService: AccountService
        let syncEngine: SyncEngine
        let contentLoader: MessageContentLoader
        let triageService: TriageService
        let composeService: ComposeService
        let startupError: String?
        let keymap: Keymap
        let keymapConfigURL: URL
        let keymapWarnings: [String]
        let keymapBannerMessage: String?
    }

    #if DEBUG
    convenience init(demoMode: Bool = false) {
        self.init(
            dependencies: demoMode ? Self.makeDemoDependencies() : Self.makeProductionDependencies(),
            isDemoMode: demoMode
        )
    }

    private static func makeDemoDependencies() -> Dependencies {
        let store: any MailStore
        do {
            store = try GRDBMailStore.inMemory()
        } catch {
            fatalError("Unable to initialize in-memory demo mail store: \(error)")
        }

        let secrets = InMemorySecretStore()
        let engine = SyncEngine(
            mailStore: store,
            secretStore: secrets,
            imapClientFactory: DemoFixture.disabledIMAPClientFactory
        )
        return Dependencies(
            mailStore: store,
            secretStore: secrets,
            accountService: AccountService(
                mailStore: store,
                secretStore: secrets,
                imapClientFactory: DemoFixture.disabledIMAPClientFactory,
                smtpClientFactory: DemoFixture.disabledSMTPClientFactory
            ),
            syncEngine: engine,
            contentLoader: MessageContentLoader(mailStore: store, syncEngine: engine),
            triageService: TriageService(mailStore: store, syncEngine: engine),
            composeService: ComposeService(
                mailStore: store,
                secretStore: secrets,
                syncEngine: engine,
                smtpClientFactory: DemoFixture.disabledSMTPClientFactory
            ),
            startupError: nil,
            keymap: .default,
            keymapConfigURL: KeymapLoader.defaultConfigURL(),
            keymapWarnings: [],
            keymapBannerMessage: nil
        )
    }
    #else
    convenience init() {
        self.init(dependencies: Self.makeProductionDependencies(), isDemoMode: false)
    }
    #endif

    private init(dependencies deps: Dependencies, isDemoMode: Bool) {
        #if DEBUG
        self.isDemoMode = isDemoMode
        #endif
        self.mailStore = deps.mailStore
        self.secretStore = deps.secretStore
        self.accountService = deps.accountService
        self.syncEngine = deps.syncEngine
        self.contentLoader = deps.contentLoader
        self.triageService = deps.triageService
        self.composeService = deps.composeService
        self.startupError = deps.startupError
        self.keymap = deps.keymap
        self.keymapConfigURL = deps.keymapConfigURL
        self.keymapWarnings = deps.keymapWarnings
        self.keymapBannerMessage = deps.keymapBannerMessage
    }

    private static func makeProductionDependencies() -> Dependencies {
        let store: any MailStore
        var initError: String?
        do {
            store = try GRDBMailStore()
        } catch {
            WispLog.error(.storage, "Failed to open local mail database: \(String(reflecting: error))")
            initError = "Failed to open local mail database: \(error.localizedDescription)"
            do {
                store = try GRDBMailStore.inMemory()
            } catch {
                fatalError("Unable to initialize fallback in-memory mail store: \(error)")
            }
        }

        let secrets = KeychainSecretStore()
        let engine = SyncEngine(mailStore: store, secretStore: secrets)
        let keymapResult = KeymapLoader.load()
        let banner = keymapResult.warnings.isEmpty ? nil : keymapResult.warnings.joined(separator: " ")

        return Dependencies(
            mailStore: store,
            secretStore: secrets,
            accountService: AccountService(mailStore: store, secretStore: secrets),
            syncEngine: engine,
            contentLoader: MessageContentLoader(mailStore: store, syncEngine: engine),
            triageService: TriageService(mailStore: store, syncEngine: engine),
            composeService: ComposeService(mailStore: store, secretStore: secrets, syncEngine: engine),
            startupError: initError,
            keymap: keymapResult.keymap,
            keymapConfigURL: keymapResult.configURL,
            keymapWarnings: keymapResult.warnings,
            keymapBannerMessage: banner
        )
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        #if DEBUG
        if isDemoMode {
            let demoStartTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let seeded = try await DemoFixture.seed(into: self.mailStore, secretStore: self.secretStore)
                    guard !Task.isCancelled else { return }
                    self.accounts = seeded.accounts
                    self.mailboxes = seeded.mailboxes
                    self.folderMessages = seeded.inboxMessages
                    self.selectedMessageId = seeded.selectedMessageId
                    self.startObservationTasks(includePolling: false)
                } catch is CancellationError {
                    return
                } catch {
                    self.startupError = "Failed to seed demo data: \(error.localizedDescription)"
                }
            }
            observationTasks = [demoStartTask]
            return
        }
        #endif

        startObservationTasks(includePolling: true)
    }

    private func startObservationTasks(includePolling: Bool) {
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
                        self.drafts = []
                    } else if previousIds != updatedIds {
                        if let selected = self.selectedMessage, !updatedIds.contains(selected.accountId) {
                            self.selectedMessageId = nil
                        }
                        if self.isSearchActive {
                            self.triggerSearch()
                        }
                        await self.reloadDrafts()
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

        let triageFailureTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.triageService.failureStream()
            for await message in stream {
                self.triageBannerMessage = message
                if self.isSearchActive {
                    self.triggerSearch()
                }
            }
        }

        let draftsTask = Task { [weak self] in
            guard let self else { return }
            await self.reloadDrafts()
        }

        var tasks: [Task<Void, Never>] = [accountsTask, mailboxesTask, statusTask, triageFailureTask, draftsTask]
        if includePolling {
            let pollingTask = Task { [weak self] in
                guard let self else { return }
                await self.syncEngine.startPolling(interval: SyncEngine.defaultPollingInterval)
                await self.syncEngine.refreshAll()
            }
            tasks.append(pollingTask)
        }

        observationTasks = tasks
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
        autoMarkReadTask?.cancel()
        autoMarkReadTask = nil
        hasStarted = false
        let engine = syncEngine
        Task {
            await engine.stopPolling()
        }
    }

    // MARK: - Sync & Accounts

    func refreshAll() {
        #if DEBUG
        if isDemoMode { return }
        #endif
        let engine = syncEngine
        Task {
            await engine.refreshAll()
        }
    }

    func refreshAccount(_ account: Account) {
        #if DEBUG
        if isDemoMode { return }
        #endif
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

    func testConnection(
        account: Account,
        password: String,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        #if DEBUG
        if isDemoMode {
            throw DemoFixtureError.networkDisabled
        }
        #endif
        try await accountService.testConnection(account: account, password: password, onProgress: onProgress)
    }

    func readPassword(forAccountId accountId: UUID) async throws -> String? {
        try await accountService.readPassword(forAccountId: accountId)
    }

    func discoverMailConfig(email: String) async -> DiscoveredMailConfig? {
        #if DEBUG
        if isDemoMode { return nil }
        #endif
        let service = autoconfigService
        return await service.discover(email: email)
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

    func mailboxHierarchy(for accountId: UUID) -> MailboxHierarchy {
        MailboxHierarchy.build(from: mailboxes(for: accountId))
    }

    func mailboxDisplayName(_ mailbox: Mailbox) -> String {
        mailbox.displayName(in: mailboxes(for: mailbox.accountId))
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

    func dismissTriageBanner() {
        triageBannerMessage = nil
    }

    func dismissKeymapBanner() {
        keymapBannerMessage = nil
    }

    // MARK: - Keyboard Commands

    func selectNextMessage() {
        let messages = displayedMessages
        guard !messages.isEmpty else { return }
        if let currentId = selectedMessageId,
           let idx = messages.firstIndex(where: { $0.id == currentId }) {
            if idx + 1 < messages.count {
                selectedMessageId = messages[idx + 1].id
            }
        } else {
            selectedMessageId = messages.first?.id
        }
    }

    func selectPreviousMessage() {
        let messages = displayedMessages
        guard !messages.isEmpty else { return }
        if let currentId = selectedMessageId,
           let idx = messages.firstIndex(where: { $0.id == currentId }) {
            if idx > 0 {
                selectedMessageId = messages[idx - 1].id
            }
        } else {
            selectedMessageId = messages.last?.id
        }
    }

    func goToInbox() {
        if !searchQuery.isEmpty {
            clearSearch()
        }
        sidebarSelection = .unifiedInbox
    }

    func perform(command: AppCommand) {
        switch command {
        case .nextMessage:
            selectNextMessage()
        case .previousMessage:
            selectPreviousMessage()
        case .archive:
            archiveSelectedMessage()
        case .trash:
            trashSelectedMessage()
        case .toggleRead:
            toggleReadSelectedMessage()
        case .toggleStar:
            toggleStarSelectedMessage()
        case .moveToFolder:
            guard selectedMessage != nil, !moveTargetsForSelectedMessage().isEmpty else { return }
            presentSheet(.moveToFolder)
        case .compose:
            startCompose()
        case .reply:
            startReply(replyAll: false)
        case .replyAll:
            startReply(replyAll: true)
        case .forward:
            startForward()
        case .focusSearch:
            if activeSheet != nil {
                pendingSearchFocus = true
                dismissActiveSheet()
            } else {
                searchFocusTrigger += 1
            }
        case .goToInbox:
            goToInbox()
        case .openCommandPalette:
            if activeSheet == .commandPalette {
                dismissActiveSheet()
            } else {
                presentSheet(.commandPalette)
            }
        case .showCheatsheet:
            if activeSheet == .cheatsheet {
                dismissActiveSheet()
            } else {
                presentSheet(.cheatsheet)
            }
        case .refresh:
            if !accounts.isEmpty && !syncStatus.isSyncing {
                refreshAll()
            }
        case .dismiss:
            if isCommandPalettePresented || isCheatsheetPresented || isMoveToFolderPresented {
                dismissActiveSheet()
            } else if isSearchFieldFocused || !searchQuery.isEmpty {
                clearSearch()
                searchUnfocusTrigger += 1
            }
        }
    }

    // MARK: - Triage Actions

    func moveTargetsForSelectedMessage() -> [Mailbox] {
        guard let message = selectedMessage else { return [] }
        return mailboxes(for: message.accountId).filter { $0.id != message.mailboxId }
    }

    func archiveSelectedMessage() {
        guard let message = selectedMessage, let messageId = message.id else { return }
        let accountMailboxes = mailboxes(for: message.accountId)
        guard let archiveMailbox = accountMailboxes.first(where: { $0.role == .archive }) else {
            triageBannerMessage = TriageError.archiveMailboxNotFound(message.accountId).localizedDescription
            return
        }
        guard archiveMailbox.id != message.mailboxId else { return }

        advanceSelectionAfterRemoving(messageId: messageId)
        #if DEBUG
        if isDemoMode, let archiveId = archiveMailbox.id {
            let store = mailStore
            Task { [weak self] in
                do {
                    try await store.moveMessage(id: messageId, toMailboxId: archiveId)
                } catch {
                    self?.triageBannerMessage = error.localizedDescription
                }
            }
            return
        }
        #endif
        let service = triageService
        Task { [weak self] in
            do {
                try await service.archive(message: message)
            } catch {
                self?.triageBannerMessage = error.localizedDescription
            }
        }
    }

    func trashSelectedMessage() {
        guard let message = selectedMessage, let messageId = message.id else { return }
        advanceSelectionAfterRemoving(messageId: messageId)
        #if DEBUG
        if isDemoMode {
            let store = mailStore
            let trashId = mailboxes(for: message.accountId).first(where: { $0.role == .trash })?.id
            Task { [weak self] in
                do {
                    if let trashId, message.mailboxId != trashId {
                        try await store.moveMessage(id: messageId, toMailboxId: trashId)
                    } else {
                        try await store.deleteMessage(id: messageId)
                    }
                } catch {
                    self?.triageBannerMessage = error.localizedDescription
                }
            }
            return
        }
        #endif
        let service = triageService
        Task { [weak self] in
            do {
                try await service.trash(message: message)
            } catch {
                self?.triageBannerMessage = error.localizedDescription
            }
        }
    }

    func toggleReadSelectedMessage() {
        guard let message = selectedMessage, let messageId = message.id else { return }
        autoMarkReadTask?.cancel()
        autoMarkReadTask = nil
        manuallyToggledReadMessageId = messageId
        applyReadState(isRead: !message.isRead, for: message)
    }

    private func applyReadState(isRead targetIsRead: Bool, for message: Message) {
        guard let messageId = message.id else { return }
        let previousIsRead = message.isRead
        guard previousIsRead != targetIsRead else { return }

        if var current = loadedMessage, current.id == messageId {
            current.isRead = targetIsRead
            loadedMessage = current
        }
        if let idx = searchResults.firstIndex(where: { $0.id == messageId }) {
            searchResults[idx].isRead = targetIsRead
        }
        #if DEBUG
        if isDemoMode {
            let store = mailStore
            Task { [weak self] in
                do {
                    try await store.updateMessageFlags(id: messageId, isRead: targetIsRead, isStarred: nil)
                } catch {
                    self?.triageBannerMessage = error.localizedDescription
                }
            }
            return
        }
        #endif
        let service = triageService
        Task { [weak self] in
            do {
                try await service.setRead(message: message, isRead: targetIsRead)
            } catch {
                guard let self else { return }
                if var current = self.loadedMessage, current.id == messageId {
                    current.isRead = previousIsRead
                    self.loadedMessage = current
                }
                if let idx = self.searchResults.firstIndex(where: { $0.id == messageId }) {
                    self.searchResults[idx].isRead = previousIsRead
                }
                self.triageBannerMessage = error.localizedDescription
            }
        }
    }

    private func scheduleAutoMarkRead(for message: Message) {
        #if DEBUG
        if isDemoMode { return }
        #endif
        guard let messageId = message.id,
              !message.isRead,
              manuallyToggledReadMessageId != messageId else {
            return
        }

        autoMarkReadTask?.cancel()
        autoMarkReadTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.autoMarkReadDelay)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.selectedMessageId == messageId,
                  self.manuallyToggledReadMessageId != messageId,
                  let current = self.selectedMessage,
                  current.id == messageId,
                  !current.isRead else {
                return
            }
            self.applyReadState(isRead: true, for: current)
        }
    }

    func toggleStarSelectedMessage() {
        guard let message = selectedMessage, let messageId = message.id else { return }
        let previousIsStarred = message.isStarred
        let targetIsStarred = !previousIsStarred
        if var current = loadedMessage, current.id == messageId {
            current.isStarred = targetIsStarred
            loadedMessage = current
        }
        if let idx = searchResults.firstIndex(where: { $0.id == messageId }) {
            searchResults[idx].isStarred = targetIsStarred
        }
        #if DEBUG
        if isDemoMode {
            let store = mailStore
            Task { [weak self] in
                do {
                    try await store.updateMessageFlags(id: messageId, isRead: nil, isStarred: targetIsStarred)
                } catch {
                    self?.triageBannerMessage = error.localizedDescription
                }
            }
            return
        }
        #endif
        let service = triageService
        Task { [weak self] in
            do {
                try await service.setStarred(message: message, isStarred: targetIsStarred)
            } catch {
                guard let self else { return }
                if var current = self.loadedMessage, current.id == messageId {
                    current.isStarred = previousIsStarred
                    self.loadedMessage = current
                }
                if let idx = self.searchResults.firstIndex(where: { $0.id == messageId }) {
                    self.searchResults[idx].isStarred = previousIsStarred
                }
                self.triageBannerMessage = error.localizedDescription
            }
        }
    }

    func moveSelectedMessage(to destinationMailbox: Mailbox) {
        guard let message = selectedMessage,
              let messageId = message.id,
              destinationMailbox.id != message.mailboxId else {
            return
        }

        let leavesCurrentScope: Bool
        switch sidebarSelection {
        case .unifiedInbox:
            leavesCurrentScope = destinationMailbox.role != .inbox
        case .mailbox:
            leavesCurrentScope = true
        }
        if leavesCurrentScope && !isSearchActive {
            advanceSelectionAfterRemoving(messageId: messageId)
        } else if let destId = destinationMailbox.id {
            if var current = loadedMessage, current.id == messageId {
                current.mailboxId = destId
                loadedMessage = current
            }
            if isSearchActive, let idx = searchResults.firstIndex(where: { $0.id == messageId }) {
                searchResults[idx].mailboxId = destId
            }
        }

        #if DEBUG
        if isDemoMode, let destId = destinationMailbox.id {
            let store = mailStore
            Task { [weak self] in
                do {
                    try await store.moveMessage(id: messageId, toMailboxId: destId)
                } catch {
                    self?.triageBannerMessage = error.localizedDescription
                }
            }
            return
        }
        #endif
        let service = triageService
        Task { [weak self] in
            do {
                try await service.move(message: message, to: destinationMailbox)
            } catch {
                self?.triageBannerMessage = error.localizedDescription
            }
        }
    }

    private func advanceSelectionAfterRemoving(messageId: Int64) {
        let currentList = displayedMessages
        if let idx = currentList.firstIndex(where: { $0.id == messageId }) {
            let nextId: Int64?
            if idx + 1 < currentList.count {
                nextId = currentList[idx + 1].id
            } else if idx > 0 {
                nextId = currentList[idx - 1].id
            } else {
                nextId = nil
            }
            if isSearchActive {
                searchResults.removeAll { $0.id == messageId }
            }
            selectedMessageId = nextId
        } else if isSearchActive {
            searchResults.removeAll { $0.id == messageId }
        }
    }

    // MARK: - Compose & Drafts

    func startCompose() {
        let accountId: UUID?
        switch sidebarSelection {
        case .mailbox(let mailbox):
            accountId = mailbox.accountId
        case .unifiedInbox:
            accountId = selectedMessage?.accountId ?? accounts.first?.id
        }
        guard let accountId else { return }
        let sessionId = UUID()
        activeDraft = composeService.newDraft(accountId: accountId)
        composeError = nil
        composeSessionId = sessionId
        presentSheet(.compose(sessionId))
    }

    func startReply(replyAll: Bool) {
        guard let message = selectedMessage,
              let account = accounts.first(where: { $0.id == message.accountId }) else {
            return
        }
        let sessionId = UUID()
        activeDraft = composeService.replyDraft(to: message, account: account, replyAll: replyAll)
        composeError = nil
        composeSessionId = sessionId
        presentSheet(.compose(sessionId))
    }

    func startForward() {
        guard let message = selectedMessage,
              let account = accounts.first(where: { $0.id == message.accountId }) else {
            return
        }
        let sessionId = UUID()
        activeDraft = composeService.forwardDraft(of: message, account: account)
        composeError = nil
        composeSessionId = sessionId
        presentSheet(.compose(sessionId))
    }

    func openDraft(_ draft: Draft) {
        let sessionId = UUID()
        activeDraft = draft
        composeError = nil
        composeSessionId = sessionId
        presentSheet(.compose(sessionId))
    }

    func saveActiveDraft(_ draft: Draft) async {
        composeError = nil
        do {
            _ = try await composeService.saveDraft(draft)
            activeDraft = nil
            composeSessionId = nil
            if case .compose = activeSheet {
                activeSheet = nil
            }
            await reloadDrafts()
        } catch {
            composeError = error.localizedDescription
        }
    }

    func sendActiveDraft(_ draft: Draft) async {
        #if DEBUG
        if isDemoMode {
            composeError = DemoFixtureError.networkDisabled.localizedDescription
            return
        }
        #endif
        guard !isSendingDraft else { return }
        isSendingDraft = true
        composeError = nil
        defer { isSendingDraft = false }

        do {
            let persisted = try await composeService.saveDraft(draft)
            activeDraft = persisted
            await reloadDrafts()

            let result = try await composeService.send(draft: persisted)
            activeDraft = nil
            composeSessionId = nil
            if case .compose = activeSheet {
                activeSheet = nil
            }
            if let warning = result.sentAppendWarning {
                triageBannerMessage = warning
            }
            await reloadDrafts()
        } catch {
            composeError = error.localizedDescription
            await reloadDrafts()
        }
    }

    func discardActiveDraft() {
        let draftId = activeDraft?.id
        activeDraft = nil
        composeSessionId = nil
        composeError = nil
        if case .compose = activeSheet {
            activeSheet = nil
        }

        if let draftId {
            let service = composeService
            Task { [weak self] in
                try? await service.deleteDraft(id: draftId)
                await self?.reloadDrafts()
            }
        }
    }

    func reloadDrafts() async {
        do {
            drafts = try await composeService.fetchDrafts()
        } catch {
            // Keep existing drafts list on transient read error.
        }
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
                if let selectedId = self.selectedMessageId {
                    if let updatedSelected = results.first(where: { $0.id == selectedId }) {
                        if var currentLoaded = self.loadedMessage, currentLoaded.id == selectedId {
                            currentLoaded.mailboxId = updatedSelected.mailboxId
                            currentLoaded.isRead = updatedSelected.isRead
                            currentLoaded.isStarred = updatedSelected.isStarred
                            currentLoaded.hasAttachments = updatedSelected.hasAttachments
                            self.loadedMessage = currentLoaded
                        }
                    } else {
                        self.selectedMessageId = nil
                    }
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
                self.scheduleAutoMarkRead(for: loaded)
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
