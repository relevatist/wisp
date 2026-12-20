import Foundation

public enum MailboxIconKind: Sendable, Equatable, Hashable {
    case inbox
    case sent
    case archive
    case trash
    case drafts
    case junk
    case starred
    case label
    case folder
}

public struct MailboxTreeNode: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let mailbox: Mailbox?
    public let isLabelBranch: Bool
    public let children: [MailboxTreeNode]

    public init(
        id: String,
        name: String,
        mailbox: Mailbox? = nil,
        isLabelBranch: Bool = false,
        children: [MailboxTreeNode] = []
    ) {
        self.id = id
        self.name = name
        self.mailbox = mailbox
        self.isLabelBranch = isLabelBranch
        self.children = children
    }
}

public struct MailboxHierarchy: Sendable, Equatable {
    public let standardMailboxes: [Mailbox]
    public let topLevelCustomMailboxes: [Mailbox]
    public let groups: [MailboxTreeNode]

    public init(
        standardMailboxes: [Mailbox],
        topLevelCustomMailboxes: [Mailbox],
        groups: [MailboxTreeNode]
    ) {
        self.standardMailboxes = standardMailboxes
        self.topLevelCustomMailboxes = topLevelCustomMailboxes
        self.groups = groups
    }

    public static func build(from mailboxes: [Mailbox]) -> MailboxHierarchy {
        let sorted = Mailbox.sortedByPriority(mailboxes)
        let standard = sorted.filter { $0.role != .custom }
        let custom = sorted.filter { $0.role == .custom }

        final class BuilderNode {
            let id: String
            let name: String
            let isLabelBranch: Bool
            var mailbox: Mailbox?
            var childrenBySegment: [String: BuilderNode] = [:]

            init(id: String, name: String, isLabelBranch: Bool) {
                self.id = id
                self.name = name
                self.isLabelBranch = isLabelBranch
            }

            func build() -> MailboxTreeNode {
                let sortedChildren = childrenBySegment.values
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    .map { $0.build() }
                return MailboxTreeNode(
                    id: id,
                    name: name,
                    mailbox: mailbox,
                    isLabelBranch: isLabelBranch,
                    children: sortedChildren
                )
            }
        }

        var rootsBySegment: [String: BuilderNode] = [:]

        for mailbox in custom {
            let segments = Mailbox.pathSegments(for: mailbox.imapName)
            guard let first = segments.first else { continue }

            let rootKey = first.lowercased()
            let isLabelRoot = rootKey == "labels"
            let rootNode: BuilderNode
            if let existing = rootsBySegment[rootKey] {
                rootNode = existing
            } else {
                rootNode = BuilderNode(id: first, name: first, isLabelBranch: isLabelRoot)
                rootsBySegment[rootKey] = rootNode
            }

            var current = rootNode
            var runningPath = first
            for segment in segments.dropFirst() {
                runningPath += "/\(segment)"
                let key = segment.lowercased()
                if let existing = current.childrenBySegment[key] {
                    current = existing
                } else {
                    let child = BuilderNode(
                        id: runningPath,
                        name: segment,
                        isLabelBranch: isLabelRoot
                    )
                    current.childrenBySegment[key] = child
                    current = child
                }
            }
            current.mailbox = mailbox
        }

        var topLevelCustom: [Mailbox] = []
        var groups: [MailboxTreeNode] = []

        for root in rootsBySegment.values {
            let built = root.build()
            if built.children.isEmpty, let mailbox = built.mailbox {
                topLevelCustom.append(mailbox)
            } else {
                groups.append(built)
            }
        }

        topLevelCustom.sort { lhs, rhs in
            let lhsStarred = lhs.imapName.caseInsensitiveCompare("Starred") == .orderedSame
            let rhsStarred = rhs.imapName.caseInsensitiveCompare("Starred") == .orderedSame
            if lhsStarred != rhsStarred {
                return lhsStarred
            }
            return lhs.imapName.localizedCaseInsensitiveCompare(rhs.imapName) == .orderedAscending
        }

        groups.sort { lhs, rhs in
            let lhsRank = Self.groupSortRank(lhs.name)
            let rhsRank = Self.groupSortRank(rhs.name)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return MailboxHierarchy(
            standardMailboxes: standard,
            topLevelCustomMailboxes: topLevelCustom,
            groups: groups
        )
    }

    private static func groupSortRank(_ name: String) -> Int {
        switch name.lowercased() {
        case "folders": return 0
        case "labels": return 1
        default: return 2
        }
    }
}

public extension Mailbox {
    static func pathSegments(for imapName: String) -> [String] {
        let segments = imapName
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        return segments.isEmpty ? [imapName] : segments
    }

    var iconKind: MailboxIconKind {
        switch role {
        case .inbox: return .inbox
        case .sent: return .sent
        case .archive: return .archive
        case .trash: return .trash
        case .drafts: return .drafts
        case .junk: return .junk
        case .custom:
            let segments = Self.pathSegments(for: imapName)
            if segments.count == 1, segments[0].caseInsensitiveCompare("Starred") == .orderedSame {
                return .starred
            }
            if segments.count > 1, segments[0].caseInsensitiveCompare("Labels") == .orderedSame {
                return .label
            }
            return .folder
        }
    }

    func displayName(in accountMailboxes: [Mailbox] = []) -> String {
        if role != .custom {
            let sameRoleCount = accountMailboxes.filter { $0.role == role }.count
            if sameRoleCount > 1 {
                return imapName
            }
            switch role {
            case .inbox: return "Inbox"
            case .sent: return "Sent"
            case .archive: return "Archive"
            case .trash: return "Trash"
            case .drafts: return "Drafts"
            case .junk: return "Junk"
            case .custom: break
            }
        }

        let segments = Self.pathSegments(for: imapName)
        if segments.count > 1 {
            let root = segments[0].lowercased()
            if root == "folders" || root == "labels" {
                return segments.dropFirst().joined(separator: " / ")
            }
            return segments.joined(separator: " / ")
        }
        return imapName
    }
}
