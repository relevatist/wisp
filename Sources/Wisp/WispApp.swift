import AppKit
import SwiftUI
import WispCore

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}

/// Alias to SwiftUI's `State` property wrapper, avoiding the `SwiftUIMacros` plugin
/// which is not bundled with macOS Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct WispApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ViewState private var appModel = AppModel()

    var body: some Scene {
        WindowGroup(WispCore.appName) {
            MainView(appModel: appModel)
                .task {
                    appDelegate.onWillTerminate = { [appModel] in
                        appModel.stop()
                    }
                    appModel.start()
                }
        }

        Settings {
            AccountsView(appModel: appModel)
                .task {
                    appModel.start()
                }
        }
    }
}

private struct MainView: View {
    let appModel: AppModel

    @ViewState private var isAddingAccount = false
    @ViewState private var isManagingAccounts = false

    var body: some View {
        VStack(spacing: 0) {
            if appModel.accounts.isEmpty {
                onboardingView
            } else {
                accountsOverview
            }

            Divider()
            peripheralStatusBar
        }
        .frame(minWidth: 720, minHeight: 480)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    appModel.refreshAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appModel.accounts.isEmpty || appModel.syncStatus.isSyncing)

                Button {
                    isManagingAccounts = true
                } label: {
                    Label("Accounts", systemImage: "person.crop.circle")
                }
            }
        }
        .sheet(isPresented: $isAddingAccount) {
            AccountEditorSheet(appModel: appModel)
        }
        .sheet(isPresented: $isManagingAccounts) {
            VStack(spacing: 0) {
                AccountsView(appModel: appModel)
                Divider()
                HStack {
                    Spacer()
                    Button("Done") {
                        isManagingAccounts = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .frame(width: 540, height: 380)
        }
    }

    private var onboardingView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "tray")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Welcome to Wisp")
                .font(.title2.weight(.medium))
            Text("A calm, keyboard-first email client. Add an IMAP/SMTP account to begin syncing your mail.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button("Add Account") {
                isAddingAccount = true
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var accountsOverview: some View {
        List {
            ForEach(appModel.accounts) { account in
                Section {
                    let accountMailboxes = appModel.mailboxes(for: account.id)
                    if accountMailboxes.isEmpty {
                        Text(appModel.syncStatus.isSyncing ? "Discovering folders..." : "No folders synced yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(accountMailboxes, id: \.imapName) { mailbox in
                            HStack(spacing: 10) {
                                Image(systemName: Self.iconName(for: mailbox.role))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                Text(mailbox.imapName)
                                Spacer()
                                if mailbox.role != .custom {
                                    Text(mailbox.role.rawValue.capitalized)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(account.displayName)
                            .font(.headline)
                        Text(account.email)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Sync") {
                            appModel.refreshAccount(account)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private var peripheralStatusBar: some View {
        HStack(spacing: 10) {
            if appModel.syncStatus.isSyncing {
                ProgressView()
                    .controlSize(.small)
            }
            Text(appModel.peripheralStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let errorText = appModel.peripheralErrorText {
                Spacer()
                Label(errorText, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(errorText)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private static func iconName(for role: MailboxRole) -> String {
        switch role {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .archive: return "archivebox"
        case .trash: return "trash"
        case .drafts: return "doc.text"
        case .junk: return "xmark.bin"
        case .custom: return "folder"
        }
    }
}
