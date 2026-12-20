import Foundation
import Testing
@testable import WispCore

@Test
func buildsProtonMailHierarchyWithFoldersLabelsAndStarred() {
    let accountId = UUID()
    let mailboxes = [
        Mailbox(id: 1, accountId: accountId, imapName: "INBOX", role: .inbox),
        Mailbox(id: 2, accountId: accountId, imapName: "Sent", role: .sent),
        Mailbox(id: 3, accountId: accountId, imapName: "Drafts", role: .drafts),
        Mailbox(id: 4, accountId: accountId, imapName: "All Mail", role: .archive),
        Mailbox(id: 5, accountId: accountId, imapName: "Archive", role: .archive),
        Mailbox(id: 6, accountId: accountId, imapName: "Trash", role: .trash),
        Mailbox(id: 7, accountId: accountId, imapName: "Spam", role: .junk),
        Mailbox(id: 8, accountId: accountId, imapName: "Folders/LinkedIn", role: .custom),
        Mailbox(id: 9, accountId: accountId, imapName: "Folders/Banking", role: .custom),
        Mailbox(id: 10, accountId: accountId, imapName: "Labels/Urgent", role: .custom),
        Mailbox(id: 11, accountId: accountId, imapName: "Labels/Receipts", role: .custom),
        Mailbox(id: 12, accountId: accountId, imapName: "Starred", role: .custom),
        Mailbox(id: 13, accountId: accountId, imapName: "Standalone", role: .custom),
    ]

    let hierarchy = MailboxHierarchy.build(from: mailboxes)

    #expect(hierarchy.standardMailboxes.map(\.imapName) == [
        "INBOX", "Sent", "Drafts", "All Mail", "Archive", "Trash", "Spam",
    ])
    #expect(hierarchy.topLevelCustomMailboxes.map(\.imapName) == ["Starred", "Standalone"])

    #expect(hierarchy.groups.map(\.name) == ["Folders", "Labels"])

    let foldersGroup = hierarchy.groups[0]
    #expect(foldersGroup.mailbox == nil)
    #expect(foldersGroup.isLabelBranch == false)
    #expect(foldersGroup.children.map(\.name) == ["Banking", "LinkedIn"])
    #expect(foldersGroup.children.compactMap(\.mailbox?.imapName) == [
        "Folders/Banking", "Folders/LinkedIn",
    ])

    let labelsGroup = hierarchy.groups[1]
    #expect(labelsGroup.mailbox == nil)
    #expect(labelsGroup.isLabelBranch == true)
    #expect(labelsGroup.children.map(\.name) == ["Receipts", "Urgent"])
    #expect(labelsGroup.children.map(\.isLabelBranch) == [true, true])
}

@Test
func buildsNestedSubfoldersWithSelectableParent() {
    let accountId = UUID()
    let mailboxes = [
        Mailbox(id: 1, accountId: accountId, imapName: "Folders/Work", role: .custom),
        Mailbox(id: 2, accountId: accountId, imapName: "Folders/Work/2026", role: .custom),
        Mailbox(id: 3, accountId: accountId, imapName: "Folders/Work/2025", role: .custom),
    ]

    let hierarchy = MailboxHierarchy.build(from: mailboxes)

    #expect(hierarchy.topLevelCustomMailboxes.isEmpty)
    #expect(hierarchy.groups.count == 1)

    let folders = hierarchy.groups[0]
    #expect(folders.name == "Folders")
    #expect(folders.mailbox == nil)
    #expect(folders.children.count == 1)

    let work = folders.children[0]
    #expect(work.name == "Work")
    #expect(work.mailbox?.imapName == "Folders/Work")
    #expect(work.children.map(\.name) == ["2025", "2026"])
}

@Test
func displayNameStripsContainerPrefixesAndDisambiguatesRoles() {
    let accountId = UUID()
    let inbox = Mailbox(id: 1, accountId: accountId, imapName: "INBOX", role: .inbox)
    let allMail = Mailbox(id: 2, accountId: accountId, imapName: "All Mail", role: .archive)
    let archive = Mailbox(id: 3, accountId: accountId, imapName: "Archive", role: .archive)
    let banking = Mailbox(id: 4, accountId: accountId, imapName: "Folders/Banking", role: .custom)
    let nested = Mailbox(id: 5, accountId: accountId, imapName: "Folders/Work/2026", role: .custom)
    let label = Mailbox(id: 6, accountId: accountId, imapName: "Labels/Urgent", role: .custom)
    let starred = Mailbox(id: 7, accountId: accountId, imapName: "Starred", role: .custom)
    let otherNested = Mailbox(id: 8, accountId: accountId, imapName: "Projects/Wisp", role: .custom)

    let all = [inbox, allMail, archive, banking, nested, label, starred, otherNested]

    #expect(inbox.displayName(in: all) == "Inbox")
    #expect(allMail.displayName(in: all) == "All Mail")
    #expect(archive.displayName(in: all) == "Archive")
    #expect(banking.displayName(in: all) == "Banking")
    #expect(nested.displayName(in: all) == "Work / 2026")
    #expect(label.displayName(in: all) == "Urgent")
    #expect(starred.displayName(in: all) == "Starred")
    #expect(otherNested.displayName(in: all) == "Projects / Wisp")
}

@Test
func mailboxIconKindMapsSpecialCustomMailboxes() {
    let accountId = UUID()
    let starred = Mailbox(accountId: accountId, imapName: "Starred", role: .custom)
    let label = Mailbox(accountId: accountId, imapName: "Labels/Receipts", role: .custom)
    let folder = Mailbox(accountId: accountId, imapName: "Folders/Banking", role: .custom)
    let inbox = Mailbox(accountId: accountId, imapName: "INBOX", role: .inbox)

    #expect(starred.iconKind == .starred)
    #expect(label.iconKind == .label)
    #expect(folder.iconKind == .folder)
    #expect(inbox.iconKind == .inbox)
}
