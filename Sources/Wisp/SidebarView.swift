import SwiftUI
import WispCore

struct SidebarView: View {
    let appModel: AppModel

    private var selectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: { appModel.sidebarSelection },
            set: { newValue in
                if let newValue {
                    appModel.sidebarSelection = newValue
                }
            }
        )
    }

    var body: some View {
        List(selection: selectionBinding) {
            Section {
                Label("Unified Inbox", systemImage: "tray.2")
                    .tag(SidebarSelection.unifiedInbox)
            }

            ForEach(appModel.accounts) { account in
                Section(account.displayName) {
                    let accountMailboxes = appModel.mailboxes(for: account.id)
                    if accountMailboxes.isEmpty {
                        Text(appModel.syncStatus.isSyncing ? "Syncing folders..." : "No folders")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(accountMailboxes, id: \.imapName) { mailbox in
                            Label(
                                displayLabel(for: mailbox, in: accountMailboxes),
                                systemImage: Self.iconName(for: mailbox.role)
                            )
                            .tag(SidebarSelection.mailbox(mailbox))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func displayLabel(for mailbox: Mailbox, in accountMailboxes: [Mailbox]) -> String {
        if mailbox.role == .custom {
            return mailbox.imapName
        }
        let sameRoleCount = accountMailboxes.filter { $0.role == mailbox.role }.count
        if sameRoleCount > 1 {
            return mailbox.imapName
        }
        return appModel.mailboxDisplayName(mailbox)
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
