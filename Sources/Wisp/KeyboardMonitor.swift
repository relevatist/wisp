import AppKit
import Foundation
import WispCore

@MainActor
final class KeyboardMonitor {
    private weak var appModel: AppModel?
    private weak var mainWindow: NSWindow?
    private var dispatcher: KeyChordDispatcher
    private var monitorToken: Any?

    init(appModel: AppModel) {
        self.appModel = appModel
        self.dispatcher = KeyChordDispatcher(keymap: appModel.keymap)
    }

    func attach(to window: NSWindow?) {
        if let window {
            mainWindow = window
        }
    }

    func start() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                self?.handleKeyDown(event) ?? false
            }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        dispatcher.reset()
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let appModel else { return false }

        let targetWindow = event.window ?? NSApp.keyWindow
        guard isTargetWindow(targetWindow) else {
            dispatcher.reset()
            return false
        }

        if dispatcher.keymap != appModel.keymap {
            dispatcher.keymap = appModel.keymap
            dispatcher.reset()
        }

        // Let compose and account management sheets handle all their own keyboard input.
        if appModel.hasBlockingSheetPresented {
            dispatcher.reset()
            return false
        }

        guard let stroke = Self.keyStroke(from: event) else {
            return false
        }

        let singleCommand = appModel.keymap.command(for: KeyChord(strokes: [stroke]))

        // When command palette or move-to-folder picker is open, let typing/arrows/return pass through
        // while still allowing dismiss (Esc or modified dismiss binding) and palette toggle (Cmd+K).
        if appModel.isCommandPalettePresented || appModel.isMoveToFolderPresented {
            if stroke == KeyStroke(key: "esc")
                || (singleCommand == .dismiss && Self.isTextInputAllowedShortcut(stroke)) {
                dispatcher.reset()
                appModel.perform(command: .dismiss)
                return true
            }
            if appModel.isCommandPalettePresented,
               singleCommand == .openCommandPalette,
               Self.isTextInputAllowedShortcut(stroke) {
                dispatcher.reset()
                appModel.perform(command: .openCommandPalette)
                return true
            }
            dispatcher.reset()
            return false
        }

        // When cheatsheet is open, allow dismiss, cheatsheet toggle, or command palette; ignore background triage keys.
        if appModel.isCheatsheetPresented {
            if singleCommand == .dismiss || stroke == KeyStroke(key: "esc") {
                dispatcher.reset()
                appModel.perform(command: .dismiss)
                return true
            }
            if singleCommand == .showCheatsheet {
                dispatcher.reset()
                appModel.perform(command: .showCheatsheet)
                return true
            }
            if singleCommand == .openCommandPalette {
                dispatcher.reset()
                appModel.perform(command: .openCommandPalette)
                return true
            }
            dispatcher.reset()
            return false
        }

        // Pass through normal text input when an NSTextView / NSTextField is first responder,
        // except Cmd+K (command palette), Cmd+R (refresh), and Esc (dismiss).
        if Self.isTextInputFocused(in: targetWindow) {
            if let command = singleCommand,
               (command == .openCommandPalette || command == .refresh || command == .dismiss),
               Self.isTextInputAllowedShortcut(stroke) {
                dispatcher.reset()
                appModel.perform(command: command)
                return true
            }
            if stroke == KeyStroke(key: "esc") {
                dispatcher.reset()
                appModel.perform(command: .dismiss)
                return true
            }
            dispatcher.reset()
            return false
        }

        switch dispatcher.handle(stroke) {
        case .matched(let command):
            appModel.perform(command: command)
            return true
        case .pendingPrefix:
            return true
        case .unmatched:
            return false
        }
    }

    private func isTargetWindow(_ window: NSWindow?) -> Bool {
        guard let window, let mainWindow else { return false }
        if window is NSPanel {
            return false
        }
        return window === mainWindow || window.sheetParent === mainWindow
    }

    private static func isTextInputFocused(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private static func isTextInputAllowedShortcut(_ stroke: KeyStroke) -> Bool {
        stroke.key == "esc"
            || stroke.modifiers.contains(.command)
            || stroke.modifiers.contains(.control)
            || stroke.modifiers.contains(.option)
    }

    private static func keyStroke(from event: NSEvent) -> KeyStroke? {
        var modifiers: KeyModifiers = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }

        switch event.keyCode {
        case 53:
            return KeyStroke(key: "esc", modifiers: modifiers)
        case 51, 117:
            return KeyStroke(key: "delete", modifiers: modifiers)
        case 36, 76:
            return KeyStroke(key: "return", modifiers: modifiers)
        case 48:
            return KeyStroke(key: "tab", modifiers: modifiers)
        case 49:
            return KeyStroke(key: "space", modifiers: modifiers)
        case 126:
            return KeyStroke(key: "up", modifiers: modifiers)
        case 125:
            return KeyStroke(key: "down", modifiers: modifiers)
        case 123:
            return KeyStroke(key: "left", modifiers: modifiers)
        case 124:
            return KeyStroke(key: "right", modifiers: modifiers)
        default:
            break
        }

        guard let chars = event.charactersIgnoringModifiers, !chars.isEmpty else {
            return nil
        }

        // Ignore non-printable function key scalars (NSUpArrowFunctionKey range 0xF700...0xF8FF).
        if let scalar = chars.unicodeScalars.first, scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
            return nil
        }

        return KeyStroke(key: chars, modifiers: modifiers)
    }
}
