import SwiftUI
import WispCore

struct SidebarView: View {
    let appModel: AppModel

    @ViewState private var collapsedGroupKeys: Set<String> = []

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
                        let hierarchy = MailboxHierarchy.build(from: accountMailboxes)

                        ForEach(hierarchy.standardMailboxes, id: \.imapName) { mailbox in
                            Label(
                                mailbox.displayName(in: accountMailboxes),
                                systemImage: mailbox.systemImageName
                            )
                            .tag(SidebarSelection.mailbox(mailbox))
                        }

                        ForEach(hierarchy.topLevelCustomMailboxes, id: \.imapName) { mailbox in
                            Label(
                                mailbox.displayName(in: accountMailboxes),
                                systemImage: mailbox.systemImageName
                            )
                            .tag(SidebarSelection.mailbox(mailbox))
                        }

                        ForEach(hierarchy.groups) { group in
                            MailboxTreeNodeView(
                                node: group,
                                accountId: account.id,
                                collapsedGroupKeys: $collapsedGroupKeys
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct MailboxTreeNodeView: View {
    let node: MailboxTreeNode
    let accountId: UUID
    @Binding var collapsedGroupKeys: Set<String>

    private var isExpandedBinding: Binding<Bool> {
        let key = "\(accountId.uuidString):\(node.id)"
        return Binding(
            get: { !collapsedGroupKeys.contains(key) },
            set: { expanded in
                if expanded {
                    collapsedGroupKeys.remove(key)
                } else {
                    collapsedGroupKeys.insert(key)
                }
            }
        )
    }

    var body: some View {
        if node.children.isEmpty {
            if let mailbox = node.mailbox {
                Label(node.name, systemImage: mailbox.systemImageName)
                    .tag(SidebarSelection.mailbox(mailbox))
            }
        } else if let mailbox = node.mailbox {
            DisclosureGroup(isExpanded: isExpandedBinding) {
                ForEach(node.children) { child in
                    MailboxTreeNodeView(
                        node: child,
                        accountId: accountId,
                        collapsedGroupKeys: $collapsedGroupKeys
                    )
                }
            } label: {
                Label(node.name, systemImage: mailbox.systemImageName)
            }
            .tag(SidebarSelection.mailbox(mailbox))
        } else {
            DisclosureGroup(isExpanded: isExpandedBinding) {
                ForEach(node.children) { child in
                    MailboxTreeNodeView(
                        node: child,
                        accountId: accountId,
                        collapsedGroupKeys: $collapsedGroupKeys
                    )
                }
            } label: {
                Text(node.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension MailboxIconKind {
    var systemImageName: String {
        switch self {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .archive: return "archivebox"
        case .trash: return "trash"
        case .drafts: return "doc.text"
        case .junk: return "xmark.bin"
        case .starred: return "star"
        case .label: return "tag"
        case .folder: return "folder"
        }
    }
}

extension Mailbox {
    var systemImageName: String {
        iconKind.systemImageName
    }
}

extension MailboxRole {
    var systemImageName: String {
        switch self {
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
