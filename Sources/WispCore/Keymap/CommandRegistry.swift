import Foundation

public enum CommandCategory: String, CaseIterable, Codable, Sendable {
    case navigation = "Navigation"
    case triage = "Triage"
    case compose = "Compose"
    case application = "Application"
}

public struct CommandMetadata: Identifiable, Hashable, Sendable {
    public var id: AppCommand { command }
    public let command: AppCommand
    public let title: String
    public let category: CommandCategory
    public let defaultChords: [KeyChord]

    public init(
        command: AppCommand,
        title: String,
        category: CommandCategory,
        defaultChords: [KeyChord]
    ) {
        self.command = command
        self.title = title
        self.category = category
        self.defaultChords = defaultChords
    }
}

public enum CommandRegistry {
    public static let allMetadata: [CommandMetadata] = [
        // Navigation
        CommandMetadata(
            command: .nextMessage,
            title: "Next Message",
            category: .navigation,
            defaultChords: [mustParse("j")]
        ),
        CommandMetadata(
            command: .previousMessage,
            title: "Previous Message",
            category: .navigation,
            defaultChords: [mustParse("k")]
        ),
        CommandMetadata(
            command: .goToInbox,
            title: "Go to Inbox",
            category: .navigation,
            defaultChords: [mustParse("g i")]
        ),
        CommandMetadata(
            command: .focusSearch,
            title: "Search Messages",
            category: .navigation,
            defaultChords: [mustParse("/")]
        ),

        // Triage
        CommandMetadata(
            command: .archive,
            title: "Archive",
            category: .triage,
            defaultChords: [mustParse("e")]
        ),
        CommandMetadata(
            command: .trash,
            title: "Trash",
            category: .triage,
            defaultChords: [mustParse("#"), mustParse("delete")]
        ),
        CommandMetadata(
            command: .toggleRead,
            title: "Toggle Read / Unread",
            category: .triage,
            defaultChords: [mustParse("u")]
        ),
        CommandMetadata(
            command: .toggleStar,
            title: "Toggle Star",
            category: .triage,
            defaultChords: [mustParse("s")]
        ),
        CommandMetadata(
            command: .moveToFolder,
            title: "Move to Folder",
            category: .triage,
            defaultChords: [mustParse("v")]
        ),

        // Compose
        CommandMetadata(
            command: .compose,
            title: "Compose",
            category: .compose,
            defaultChords: [mustParse("c")]
        ),
        CommandMetadata(
            command: .reply,
            title: "Reply",
            category: .compose,
            defaultChords: [mustParse("r")]
        ),
        CommandMetadata(
            command: .replyAll,
            title: "Reply All",
            category: .compose,
            defaultChords: [mustParse("a")]
        ),
        CommandMetadata(
            command: .forward,
            title: "Forward",
            category: .compose,
            defaultChords: [mustParse("f")]
        ),

        // Application
        CommandMetadata(
            command: .openCommandPalette,
            title: "Command Palette",
            category: .application,
            defaultChords: [mustParse("cmd+k")]
        ),
        CommandMetadata(
            command: .showCheatsheet,
            title: "Keyboard Shortcuts",
            category: .application,
            defaultChords: [mustParse("?")]
        ),
        CommandMetadata(
            command: .refresh,
            title: "Refresh Mail",
            category: .application,
            defaultChords: [mustParse("cmd+r")]
        ),
        CommandMetadata(
            command: .dismiss,
            title: "Dismiss / Clear",
            category: .application,
            defaultChords: [mustParse("esc")]
        ),
    ]

    private static let metadataByCommand: [AppCommand: CommandMetadata] = Dictionary(
        uniqueKeysWithValues: allMetadata.map { ($0.command, $0) }
    )

    public static func metadata(for command: AppCommand) -> CommandMetadata {
        metadataByCommand[command]!
    }

    public static func metadata(in category: CommandCategory) -> [CommandMetadata] {
        allMetadata.filter { $0.category == category }
    }

    private static func mustParse(_ raw: String) -> KeyChord {
        guard let chord = KeyChord.parse(raw) else {
            preconditionFailure("Invalid built-in default chord: \(raw)")
        }
        return chord
    }
}
