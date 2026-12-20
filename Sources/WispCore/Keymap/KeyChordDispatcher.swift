import Foundation

public enum KeyDispatchResult: Equatable, Sendable {
    case matched(AppCommand)
    case pendingPrefix
    case unmatched
}

public struct KeyChordDispatcher: Sendable {
    public var keymap: Keymap
    public let chordTimeout: TimeInterval

    private var pendingStrokes: [KeyStroke] = []
    private var pendingTimestamp: Date?

    public init(keymap: Keymap, chordTimeout: TimeInterval = 1.5) {
        self.keymap = keymap
        self.chordTimeout = chordTimeout
    }

    public var hasPendingPrefix: Bool {
        !pendingStrokes.isEmpty
    }

    public mutating func reset() {
        pendingStrokes.removeAll()
        pendingTimestamp = nil
    }

    public mutating func handle(_ stroke: KeyStroke, at now: Date = Date()) -> KeyDispatchResult {
        if !pendingStrokes.isEmpty, let timestamp = pendingTimestamp {
            if now.timeIntervalSince(timestamp) <= chordTimeout {
                let candidate = pendingStrokes + [stroke]
                if keymap.hasPrefix(candidate) {
                    pendingStrokes = candidate
                    pendingTimestamp = now
                    return .pendingPrefix
                }
                reset()
                if let command = keymap.command(for: KeyChord(strokes: candidate)) {
                    return .matched(command)
                }
                return .unmatched
            } else {
                reset()
            }
        }

        let single = [stroke]
        if keymap.hasPrefix(single) {
            pendingStrokes = single
            pendingTimestamp = now
            return .pendingPrefix
        }

        if let command = keymap.command(for: KeyChord(strokes: single)) {
            return .matched(command)
        }

        return .unmatched
    }
}
