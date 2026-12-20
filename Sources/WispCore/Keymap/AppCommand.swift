import Foundation

public enum AppCommand: String, CaseIterable, Codable, Sendable {
    case nextMessage, previousMessage, archive, trash, toggleRead, toggleStar
    case moveToFolder, compose, reply, replyAll, forward, focusSearch, goToInbox
    case openCommandPalette, showCheatsheet, refresh, dismiss
}
