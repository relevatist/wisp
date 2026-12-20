import Foundation

public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

public struct KeyStroke: Hashable, Sendable {
    public let key: String
    public let modifiers: KeyModifiers

    public init(key: String, modifiers: KeyModifiers = []) {
        let normalized = Self.normalize(key: key, modifiers: modifiers)
        self.key = normalized.key
        self.modifiers = normalized.modifiers
    }

    public var displayString: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Opt") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Cmd") }
        parts.append(Self.displayKey(key, hasModifiers: !modifiers.isEmpty))
        return parts.joined(separator: "+")
    }

    public static func parse(_ token: String) -> KeyStroke? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed == "+" {
            return KeyStroke(key: "+", modifiers: [])
        }

        let rawParts: [String]
        if trimmed.hasSuffix("++") {
            let prefix = String(trimmed.dropLast(2))
            guard !prefix.isEmpty else { return nil }
            rawParts = prefix.split(separator: "+", omittingEmptySubsequences: false).map(String.init) + ["+"]
        } else {
            rawParts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        }

        guard let keyPart = rawParts.last, !keyPart.isEmpty else {
            return nil
        }

        var modifiers: KeyModifiers = []
        for modPart in rawParts.dropLast() {
            guard !modPart.isEmpty else { return nil }
            switch modPart.lowercased() {
            case "cmd", "command", "meta":
                modifiers.insert(.command)
            case "shift":
                modifiers.insert(.shift)
            case "opt", "option", "alt":
                modifiers.insert(.option)
            case "ctrl", "control":
                modifiers.insert(.control)
            default:
                return nil
            }
        }

        guard let canonicalKey = canonicalizeParsedKey(keyPart) else {
            return nil
        }
        return KeyStroke(key: canonicalKey, modifiers: modifiers)
    }

    private static let namedKeyAliases: [String: String] = [
        "delete": "delete",
        "backspace": "delete",
        "del": "delete",
        "esc": "esc",
        "escape": "esc",
        "return": "return",
        "enter": "return",
        "tab": "tab",
        "space": "space",
        "up": "up",
        "arrowup": "up",
        "down": "down",
        "arrowdown": "down",
        "left": "left",
        "arrowleft": "left",
        "right": "right",
        "arrowright": "right",
    ]

    private static func canonicalizeParsedKey(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if let named = namedKeyAliases[lower] {
            return named
        }
        if raw.count == 1, let scalar = raw.unicodeScalars.first, !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            if isASCIILetter(scalar) {
                return lower
            }
            return raw
        }
        return nil
    }

    private static func normalize(key: String, modifiers: KeyModifiers) -> (key: String, modifiers: KeyModifiers) {
        let lower = key.lowercased()
        if let named = namedKeyAliases[lower] {
            return (named, modifiers)
        }
        if key == " " {
            return ("space", modifiers)
        }

        if key.count == 1, let scalar = key.unicodeScalars.first {
            if isASCIILetter(scalar) {
                return (lower, modifiers)
            }
            if !isASCIIDigit(scalar) && !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                // Shifted punctuation (for example '#' or '?') already encodes shift in the character itself.
                var normalizedModifiers = modifiers
                normalizedModifiers.remove(.shift)
                return (key, normalizedModifiers)
            }
        }

        return (lower, modifiers)
    }

    private static func displayKey(_ key: String, hasModifiers: Bool) -> String {
        switch key {
        case "delete": return "Delete"
        case "esc": return "Esc"
        case "return": return "Return"
        case "tab": return "Tab"
        case "space": return "Space"
        case "up": return "Up"
        case "down": return "Down"
        case "left": return "Left"
        case "right": return "Right"
        default:
            if hasModifiers, key.count == 1, let scalar = key.unicodeScalars.first, isASCIILetter(scalar) {
                return key.uppercased()
            }
            return key
        }
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 48 && scalar.value <= 57
    }
}

public struct KeyChord: Hashable, Sendable {
    public let strokes: [KeyStroke]

    public init(strokes: [KeyStroke]) {
        self.strokes = strokes
    }

    public var displayString: String {
        strokes.map(\.displayString).joined(separator: " ")
    }

    public static func parse(_ raw: String) -> KeyChord? {
        let tokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }

        var strokes: [KeyStroke] = []
        strokes.reserveCapacity(tokens.count)
        for token in tokens {
            guard let stroke = KeyStroke.parse(token) else {
                return nil
            }
            strokes.append(stroke)
        }
        return KeyChord(strokes: strokes)
    }
}
