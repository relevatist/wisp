import Foundation
import Testing
@testable import WispCore

@Test
func commandRegistryCoversAllCommands() {
    let registered = CommandRegistry.allMetadata.map(\.command)
    #expect(registered.count == AppCommand.allCases.count)
    #expect(Set(registered) == Set(AppCommand.allCases))

    for command in AppCommand.allCases {
        let meta = CommandRegistry.metadata(for: command)
        #expect(!meta.title.isEmpty)
        #expect(!meta.defaultChords.isEmpty)
    }

    let groupedCount = CommandCategory.allCases.reduce(0) { total, category in
        total + CommandRegistry.metadata(in: category).count
    }
    #expect(groupedCount == AppCommand.allCases.count)
}

@Test
func keyChordParseAndDisplayString() {
    let cmdK = KeyChord.parse("cmd+k")
    #expect(cmdK == KeyChord.parse("Cmd+K"))
    #expect(cmdK?.displayString == "Cmd+K")

    let goInbox = KeyChord.parse("g i")
    #expect(goInbox?.strokes.count == 2)
    #expect(goInbox?.displayString == "g i")

    let deleteChord = KeyChord.parse("delete")
    #expect(deleteChord == KeyChord.parse("backspace"))
    #expect(deleteChord?.displayString == "Delete")

    let escChord = KeyChord.parse("esc")
    #expect(escChord == KeyChord.parse("escape"))
    #expect(escChord?.displayString == "Esc")

    let hashChord = KeyChord.parse("#")
    #expect(hashChord == KeyChord.parse("shift+#"))
    #expect(hashChord?.strokes == [KeyStroke(key: "#", modifiers: [.shift])])
    #expect(hashChord?.displayString == "#")

    let questionChord = KeyChord.parse("?")
    #expect(questionChord == KeyChord.parse("shift+?"))
    #expect(questionChord?.displayString == "?")

    let slashChord = KeyChord.parse("/")
    #expect(slashChord?.displayString == "/")

    #expect(KeyChord.parse("") == nil)
    #expect(KeyChord.parse("   ") == nil)
    #expect(KeyChord.parse("foo+k") == nil)
    #expect(KeyChord.parse("cmd+") == nil)
    #expect(KeyChord.parse("notakey") == nil)
}

@Test
func defaultKeymapMatchesAllDefaultBindings() throws {
    let keymap = Keymap.default

    let expected: [(String, AppCommand)] = [
        ("j", .nextMessage),
        ("k", .previousMessage),
        ("e", .archive),
        ("#", .trash),
        ("delete", .trash),
        ("u", .toggleRead),
        ("s", .toggleStar),
        ("v", .moveToFolder),
        ("c", .compose),
        ("r", .reply),
        ("a", .replyAll),
        ("f", .forward),
        ("/", .focusSearch),
        ("g i", .goToInbox),
        ("cmd+k", .openCommandPalette),
        ("?", .showCheatsheet),
        ("cmd+r", .refresh),
        ("esc", .dismiss),
    ]

    for (rawChord, command) in expected {
        let chord = try #require(KeyChord.parse(rawChord))
        #expect(keymap.command(for: chord) == command)
    }

    #expect(keymap.hasPrefix(KeyStroke(key: "g")))
    #expect(!keymap.hasPrefix(KeyStroke(key: "j")))
    #expect(keymap.chords(for: .trash).count == 2)
    #expect(keymap.displayBinding(for: .trash) == "# / Delete")
    #expect(keymap.chord(for: .openCommandPalette)?.displayString == "Cmd+K")
}

@Test
func keymapLoaderResolvesApplicationSupportConfigURL() {
    let customAppSupport = URL(fileURLWithPath: "/tmp/custom-app-support", isDirectory: true)
    let customURL = KeymapLoader.defaultConfigURL(applicationSupportDirectory: customAppSupport)
    #expect(customURL.path == "/tmp/custom-app-support/Wisp/keybindings.json")

    let expectedFallback = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent("Wisp", isDirectory: true)
        .appendingPathComponent("keybindings.json", isDirectory: false)
    let fallbackURL = KeymapLoader.defaultConfigURL(applicationSupportDirectory: nil)
    #expect(fallbackURL.path == expectedFallback.path)
}

@Test
func keymapLoaderEnsuresConfigFileExistsWithoutOverwriting() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wisp-config-create-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let configURL = tempDir
        .appendingPathComponent("Wisp", isDirectory: true)
        .appendingPathComponent("keybindings.json", isDirectory: false)

    try KeymapLoader.ensureConfigFileExists(at: configURL)
    #expect(try String(contentsOf: configURL, encoding: .utf8) == "{}\n")

    let customJSON = "{\n  \"archive\": \"y\"\n}\n"
    try Data(customJSON.utf8).write(to: configURL)
    try KeymapLoader.ensureConfigFileExists(at: configURL)
    #expect(try String(contentsOf: configURL, encoding: .utf8) == customJSON)
}

@Test
func keymapLoaderHandlesMissingFileQuietly() {
    let missingURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("wisp-missing-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("keybindings.json")

    let result = KeymapLoader.load(from: missingURL)
    #expect(result.keymap == .default)
    #expect(result.warnings.isEmpty)
    #expect(result.configURL == missingURL)
}

@Test
func keymapLoaderAppliesSparseOverridesAndResolvesConflicts() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wisp-keymap-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let configURL = tempDir.appendingPathComponent("keybindings.json")
    let json = """
    {
      "archive": "j",
      "goToInbox": "g n",
      "trash": ["d", "delete"]
    }
    """
    try Data(json.utf8).write(to: configURL)

    let result = KeymapLoader.load(from: configURL)
    #expect(result.warnings.isEmpty)

    let jChord = try #require(KeyChord.parse("j"))
    let eChord = try #require(KeyChord.parse("e"))
    let gnChord = try #require(KeyChord.parse("g n"))
    let giChord = try #require(KeyChord.parse("g i"))
    let dChord = try #require(KeyChord.parse("d"))
    let delChord = try #require(KeyChord.parse("delete"))
    let kChord = try #require(KeyChord.parse("k"))

    // Override wins conflict over nextMessage's default 'j'.
    #expect(result.keymap.command(for: jChord) == .archive)
    #expect(result.keymap.chords(for: .nextMessage).isEmpty)
    #expect(result.keymap.command(for: eChord) == nil)

    // Multi-stroke override replaces previous chord.
    #expect(result.keymap.command(for: gnChord) == .goToInbox)
    #expect(result.keymap.command(for: giChord) == nil)
    #expect(result.keymap.hasPrefix(KeyStroke(key: "g")))

    // Array override binds multiple chords.
    #expect(result.keymap.command(for: dChord) == .trash)
    #expect(result.keymap.command(for: delChord) == .trash)

    // Unmentioned commands keep defaults.
    #expect(result.keymap.command(for: kChord) == .previousMessage)
}

@Test
func keymapResolvesPrefixConflictsInBothDirections() throws {
    let configURL = URL(fileURLWithPath: "/tmp/keybindings.json")

    // Single-stroke override 'g' must strip multi-stroke default 'g i' from goToInbox.
    let singleOverridesPrefix = KeymapLoader.load(
        data: Data(#"{"archive": "g"}"#.utf8),
        configURL: configURL
    )
    let gChord = try #require(KeyChord.parse("g"))
    let giChord = try #require(KeyChord.parse("g i"))
    #expect(singleOverridesPrefix.keymap.command(for: gChord) == .archive)
    #expect(singleOverridesPrefix.keymap.command(for: giChord) == nil)
    #expect(singleOverridesPrefix.keymap.chords(for: .goToInbox).isEmpty)
    #expect(!singleOverridesPrefix.keymap.hasPrefix(KeyStroke(key: "g")))

    // Multi-stroke override 'j i' must strip single-stroke default 'j' from nextMessage.
    let multiOverridesSingle = KeymapLoader.load(
        data: Data(#"{"goToInbox": "j i"}"#.utf8),
        configURL: configURL
    )
    let jChord = try #require(KeyChord.parse("j"))
    let jiChord = try #require(KeyChord.parse("j i"))
    #expect(multiOverridesSingle.keymap.command(for: jiChord) == .goToInbox)
    #expect(multiOverridesSingle.keymap.command(for: jChord) == nil)
    #expect(multiOverridesSingle.keymap.chords(for: .nextMessage).isEmpty)
    #expect(multiOverridesSingle.keymap.hasPrefix(KeyStroke(key: "j")))

    // Intra-command prefix conflict keeps the earlier chord and drops the conflicting later chord.
    let intraCommandConflict = KeymapLoader.load(
        data: Data(#"{"trash": ["g", "g i"]}"#.utf8),
        configURL: configURL
    )
    #expect(intraCommandConflict.keymap.chords(for: .trash) == [gChord])
    #expect(intraCommandConflict.keymap.command(for: gChord) == .trash)
    #expect(intraCommandConflict.keymap.command(for: giChord) == nil)
    #expect(!intraCommandConflict.keymap.hasPrefix(KeyStroke(key: "g")))
}

@Test
func keymapLoaderWarnsOnInvalidEntriesWhilePreservingValidOverrides() throws {
    let configURL = URL(fileURLWithPath: "/tmp/keybindings.json")
    let json = """
    {
      "archive": "y",
      "unknownAction": "z",
      "compose": "badmod+c",
      "reply": 42
    }
    """

    let result = KeymapLoader.load(data: Data(json.utf8), configURL: configURL)
    #expect(result.warnings.count == 3)

    let yChord = try #require(KeyChord.parse("y"))
    let cChord = try #require(KeyChord.parse("c"))
    let rChord = try #require(KeyChord.parse("r"))

    #expect(result.keymap.command(for: yChord) == .archive)
    #expect(result.keymap.command(for: cChord) == .compose)
    #expect(result.keymap.command(for: rChord) == .reply)
}

@Test
func keymapLoaderFallsBackToDefaultsOnMalformedJSON() {
    let configURL = URL(fileURLWithPath: "/tmp/keybindings.json")

    let malformed = KeymapLoader.load(data: Data("{not json".utf8), configURL: configURL)
    #expect(malformed.keymap == .default)
    #expect(malformed.warnings.count == 1)

    let wrongRoot = KeymapLoader.load(data: Data("[\"j\"]".utf8), configURL: configURL)
    #expect(wrongRoot.keymap == .default)
    #expect(wrongRoot.warnings.count == 1)
}

@Test
func keyChordDispatcherHandlesSingleChordTimeoutAndUnmatched() {
    var dispatcher = KeyChordDispatcher(keymap: .default, chordTimeout: 1.5)
    let t0 = Date(timeIntervalSince1970: 1_000)

    // Single-key match.
    #expect(dispatcher.handle(KeyStroke(key: "j"), at: t0) == .matched(.nextMessage))
    #expect(!dispatcher.hasPendingPrefix)

    // Multi-stroke chord 'g i' within timeout.
    #expect(dispatcher.handle(KeyStroke(key: "g"), at: t0) == .pendingPrefix)
    #expect(dispatcher.hasPendingPrefix)
    #expect(dispatcher.handle(KeyStroke(key: "i"), at: t0.addingTimeInterval(0.5)) == .matched(.goToInbox))
    #expect(!dispatcher.hasPendingPrefix)

    // Multi-stroke chord expires after timeout; second key is evaluated fresh.
    #expect(dispatcher.handle(KeyStroke(key: "g"), at: t0) == .pendingPrefix)
    #expect(dispatcher.handle(KeyStroke(key: "i"), at: t0.addingTimeInterval(2.0)) == .unmatched)
    #expect(!dispatcher.hasPendingPrefix)

    #expect(dispatcher.handle(KeyStroke(key: "g"), at: t0) == .pendingPrefix)
    #expect(dispatcher.handle(KeyStroke(key: "j"), at: t0.addingTimeInterval(2.0)) == .matched(.nextMessage))

    // Unmatched second key clears pending state without firing single-key action.
    #expect(dispatcher.handle(KeyStroke(key: "g"), at: t0) == .pendingPrefix)
    #expect(dispatcher.handle(KeyStroke(key: "e"), at: t0.addingTimeInterval(0.2)) == .unmatched)
    #expect(!dispatcher.hasPendingPrefix)

    // Subsequent single key works cleanly.
    #expect(dispatcher.handle(KeyStroke(key: "e"), at: t0.addingTimeInterval(0.3)) == .matched(.archive))
}
