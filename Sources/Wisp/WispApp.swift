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
    @ViewState private var appModel: AppModel
    @ViewState private var keyboardMonitor: KeyboardMonitor

    init() {
        #if DEBUG
        let model = AppModel(demoMode: CommandLine.arguments.contains("--demo"))
        #else
        let model = AppModel()
        #endif
        _appModel = ViewState(initialValue: model)
        _keyboardMonitor = ViewState(initialValue: KeyboardMonitor(appModel: model))
    }

    var body: some Scene {
        WindowGroup(WispCore.appName) {
            MainView(appModel: appModel) { window in
                keyboardMonitor.attach(to: window)
            }
            .task {
                keyboardMonitor.start()

                appDelegate.onWillTerminate = { [appModel, keyboardMonitor] in
                    keyboardMonitor.stop()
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
    let onWindowAvailable: (NSWindow) -> Void

    @ViewState private var columnVisibility: NavigationSplitViewVisibility = .all
    @ViewState private var showErrorPopover = false

    private var activeSheetBinding: Binding<ActiveSheet?> {
        Binding(
            get: { appModel.activeSheet },
            set: { newValue in
                if newValue == nil {
                    appModel.dismissActiveSheet()
                } else {
                    appModel.activeSheet = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if appModel.accounts.isEmpty {
                onboardingView
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    SidebarView(appModel: appModel)
                        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
                } content: {
                    MessageListView(appModel: appModel)
                        .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 460)
                } detail: {
                    MessageDetailView(appModel: appModel)
                }
            }

            Divider()
            peripheralStatusBar
        }
        .frame(minWidth: 880, minHeight: 540)
        .background(MainWindowObserver(onWindowAvailable: onWindowAvailable))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    appModel.startCompose()
                } label: {
                    Label("Compose", systemImage: "square.and.pencil")
                }
                .disabled(appModel.accounts.isEmpty)

                if !appModel.drafts.isEmpty {
                    Menu {
                        ForEach(appModel.drafts, id: \.id) { draft in
                            Button(draftMenuTitle(for: draft)) {
                                appModel.openDraft(draft)
                            }
                        }
                    } label: {
                        Label("Drafts", systemImage: "doc.text")
                    }
                    .help("Open saved draft")
                }

                Button {
                    appModel.refreshAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(appModel.accounts.isEmpty || appModel.syncStatus.isSyncing)

                Button {
                    appModel.perform(command: .openCommandPalette)
                } label: {
                    Label("Commands", systemImage: "command")
                }
                .help("Command Palette (\(appModel.keymap.displayBinding(for: .openCommandPalette)))")

                Button {
                    appModel.perform(command: .showCheatsheet)
                } label: {
                    Label("Shortcuts", systemImage: "keyboard")
                }
                .help("Keyboard Shortcuts (\(appModel.keymap.displayBinding(for: .showCheatsheet)))")

                Button {
                    appModel.presentSheet(.manageAccounts)
                } label: {
                    Label("Accounts", systemImage: "person.crop.circle")
                }
            }
        }
        .sheet(item: activeSheetBinding, onDismiss: {
            appModel.handleSheetDismissed()
        }) { sheet in
            switch sheet {
            case .compose(let sessionId):
                if let draft = appModel.activeDraft {
                    ComposeView(appModel: appModel, initialDraft: draft)
                        .id(sessionId)
                        .interactiveDismissDisabled(appModel.isSendingDraft)
                }
            case .addAccount:
                AccountEditorSheet(appModel: appModel)
            case .manageAccounts:
                VStack(spacing: 0) {
                    AccountsView(appModel: appModel)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Done") {
                            appModel.dismissActiveSheet()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .frame(width: 540, height: 380)
            case .commandPalette:
                CommandPaletteView(appModel: appModel)
            case .cheatsheet:
                CheatsheetView(appModel: appModel)
            case .moveToFolder:
                MoveToFolderSheet(appModel: appModel)
            }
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
                appModel.presentSheet(.addAccount)
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func draftMenuTitle(for draft: Draft) -> String {
        let subject = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipient = draft.to.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subject.isEmpty && !recipient.isEmpty {
            return "\(subject) - \(recipient)"
        }
        if !subject.isEmpty {
            return subject
        }
        if !recipient.isEmpty {
            return "(No Subject) - \(recipient)"
        }
        return "(Untitled Draft)"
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

            if let triageBanner = appModel.triageBannerMessage {
                Spacer()
                dismissibleBanner(triageBanner) {
                    appModel.dismissTriageBanner()
                }
            } else if let keymapBanner = appModel.keymapBannerMessage {
                Spacer()
                dismissibleBanner(keymapBanner) {
                    appModel.dismissKeymapBanner()
                }
            } else if let errorText = appModel.peripheralErrorText {
                Spacer()
                Button {
                    showErrorPopover.toggle()
                } label: {
                    Label(errorText, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(.plain)
                .help("Click to view full error details")
                .popover(isPresented: $showErrorPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Sync Status Details")
                            .font(.headline)
                        ScrollView {
                            Text(errorText)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)
                        HStack {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(errorText, forType: .string)
                            }
                            Button("Reveal Log File") {
                                let logURL = WispLog.logFileURL
                                if FileManager.default.fileExists(atPath: logURL.path) {
                                    NSWorkspace.shared.activateFileViewerSelecting([logURL])
                                } else {
                                    NSWorkspace.shared.open(logURL.deletingLastPathComponent())
                                }
                            }
                            Spacer()
                            Button("Close") {
                                showErrorPopover = false
                            }
                        }
                    }
                    .padding(14)
                    .frame(width: 440)
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func dismissibleBanner(_ message: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
    }
}

private struct MainWindowObserver: NSViewRepresentable {
    let onWindowAvailable: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowReportingView()
        view.onWindowAvailable = onWindowAvailable
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let reportingView = nsView as? WindowReportingView {
            reportingView.onWindowAvailable = onWindowAvailable
            if let window = reportingView.window {
                onWindowAvailable(window)
            }
        }
    }

    private final class WindowReportingView: NSView {
        var onWindowAvailable: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAvailable?(window)
            }
        }
    }
}
