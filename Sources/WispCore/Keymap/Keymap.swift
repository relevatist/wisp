import Foundation

public struct Keymap: Sendable, Equatable {
    private let commandToChords: [AppCommand: [KeyChord]]
    private let chordToCommand: [KeyChord: AppCommand]
    private let prefixes: Set<[KeyStroke]>

    public static let `default` = Keymap()

    public init(overrides: [AppCommand: [KeyChord]] = [:]) {
        var resolved: [AppCommand: [KeyChord]] = [:]
        for meta in CommandRegistry.allMetadata {
            resolved[meta.command] = meta.defaultChords
        }

        // Apply overrides in deterministic command order so user overrides win conflicts cleanly.
        for command in AppCommand.allCases {
            guard let newChords = overrides[command] else { continue }
            var deduplicated: [KeyChord] = []
            for chord in newChords where !chord.strokes.isEmpty {
                if !deduplicated.contains(where: { Self.chordsConflict($0, chord) }) {
                    deduplicated.append(chord)
                }
            }
            for other in AppCommand.allCases where other != command {
                if let existing = resolved[other] {
                    resolved[other] = existing.filter { existingChord in
                        !deduplicated.contains { Self.chordsConflict($0, existingChord) }
                    }
                }
            }
            resolved[command] = deduplicated
        }

        var reverse: [KeyChord: AppCommand] = [:]
        var prefixSet: Set<[KeyStroke]> = []

        for meta in CommandRegistry.allMetadata {
            let chords = resolved[meta.command] ?? []
            for chord in chords where !chord.strokes.isEmpty {
                reverse[chord] = meta.command
                if chord.strokes.count > 1 {
                    for length in 1..<chord.strokes.count {
                        prefixSet.insert(Array(chord.strokes.prefix(length)))
                    }
                }
            }
        }

        self.commandToChords = resolved
        self.chordToCommand = reverse
        self.prefixes = prefixSet
    }

    public func command(for chord: KeyChord) -> AppCommand? {
        chordToCommand[chord]
    }

    public func chord(for command: AppCommand) -> KeyChord? {
        commandToChords[command]?.first
    }

    public func chords(for command: AppCommand) -> [KeyChord] {
        commandToChords[command] ?? []
    }

    public func hasPrefix(_ stroke: KeyStroke) -> Bool {
        prefixes.contains([stroke])
    }

    public func hasPrefix(_ strokes: [KeyStroke]) -> Bool {
        prefixes.contains(strokes)
    }

    public func displayBinding(for command: AppCommand) -> String {
        let active = chords(for: command)
        guard !active.isEmpty else { return "Unbound" }
        return active.map(\.displayString).joined(separator: " / ")
    }

    private static func chordsConflict(_ lhs: KeyChord, _ rhs: KeyChord) -> Bool {
        let minCount = min(lhs.strokes.count, rhs.strokes.count)
        guard minCount > 0 else { return false }
        return lhs.strokes.prefix(minCount).elementsEqual(rhs.strokes.prefix(minCount))
    }
}

public struct KeymapLoadResult: Sendable, Equatable {
    public let keymap: Keymap
    public let warnings: [String]
    public let configURL: URL

    public init(keymap: Keymap, warnings: [String], configURL: URL) {
        self.keymap = keymap
        self.warnings = warnings
        self.configURL = configURL
    }
}

/// Loads sparse user keybinding overrides from `$XDG_CONFIG_HOME/wisp/keybindings.json` (or
/// `~/.config/wisp/keybindings.json`). Uses built-in `Codable` JSON rather than TOML to avoid an
/// extra parser dependency.
public enum KeymapLoader {
    public static func defaultConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("wisp", isDirectory: true)
                .appendingPathComponent("keybindings.json", isDirectory: false)
        }
        return homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("wisp", isDirectory: true)
            .appendingPathComponent("keybindings.json", isDirectory: false)
    }

    public static func load(
        from url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> KeymapLoadResult {
        let targetURL = url ?? defaultConfigURL(environment: environment, homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            return KeymapLoadResult(keymap: .default, warnings: [], configURL: targetURL)
        }

        do {
            let data = try Data(contentsOf: targetURL)
            return load(data: data, configURL: targetURL)
        } catch {
            return KeymapLoadResult(
                keymap: .default,
                warnings: ["Could not read keybindings.json: \(error.localizedDescription)"],
                configURL: targetURL
            )
        }
    }

    public static func load(data: Data, configURL: URL) -> KeymapLoadResult {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return KeymapLoadResult(
                keymap: .default,
                warnings: ["Invalid keybindings.json: malformed JSON. Using default shortcuts."],
                configURL: configURL
            )
        }

        guard let dictionary = jsonObject as? [String: Any] else {
            return KeymapLoadResult(
                keymap: .default,
                warnings: ["Invalid keybindings.json: expected a JSON object. Using default shortcuts."],
                configURL: configURL
            )
        }

        var overrides: [AppCommand: [KeyChord]] = [:]
        var warnings: [String] = []

        for key in dictionary.keys.sorted() {
            guard let command = AppCommand(rawValue: key) else {
                warnings.append("Ignored unknown command '\(key)' in keybindings.json.")
                continue
            }

            let rawValue = dictionary[key]
            let rawChords: [String]
            if let single = rawValue as? String {
                rawChords = [single]
            } else if let array = rawValue as? [String] {
                rawChords = array
            } else {
                warnings.append("Ignored invalid binding for '\(key)' in keybindings.json.")
                continue
            }

            if rawChords.isEmpty {
                overrides[command] = []
                continue
            }

            var parsedChords: [KeyChord] = []
            for chordString in rawChords {
                if let chord = KeyChord.parse(chordString) {
                    if !parsedChords.contains(chord) {
                        parsedChords.append(chord)
                    }
                } else {
                    warnings.append("Ignored invalid shortcut '\(chordString)' for '\(key)' in keybindings.json.")
                }
            }

            if !parsedChords.isEmpty {
                overrides[command] = parsedChords
            }
        }

        return KeymapLoadResult(
            keymap: Keymap(overrides: overrides),
            warnings: warnings,
            configURL: configURL
        )
    }
}
