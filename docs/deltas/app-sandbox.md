---
status: active
---
# App Sandbox

## Goal
Enable macOS App Sandbox for `Wisp.app` to limit host supply-chain and runtime blast radius while preserving mail sync, attachments, logging, and user-editable keybindings.

Out of scope: App Store distribution, notarization, Apple Developer ID provisioning, sandboxing `swift test` CLI execution, migrating existing unsandboxed local data, and persisting read access to saved draft attachments across app restarts (users re-attach files if sending a saved draft after quitting).

## Users

### Jobs to be done
- Wisp macOS user: run Wisp inside macOS App Sandbox so a bug or compromised dependency cannot read arbitrary files on the Mac, while still syncing IMAP/SMTP, attaching and saving files through standard pickers, viewing logs, and editing custom keybindings without hunting for container paths.
- Wisp developer: build and sign a sandboxed `Wisp.app` with SwiftPM and Command Line Tools (no Xcode or Apple Developer account), with an optional stable signing identity to avoid repeated Keychain prompts across local rebuilds.

### User stories
1. As a Wisp macOS user, I want `Wisp.app` to run under macOS App Sandbox, so that a runtime bug or compromised dependency cannot access files outside the app container unless I explicitly select them.
2. As a Wisp macOS user, I want IMAP/SMTP sync, Keychain credentials, attaching files, saving attachments, opening links, and revealing logs to keep working inside the sandbox, so that my daily mail workflow is unchanged.
3. As a Wisp macOS user, I want to open my keybindings file directly from the `?` cheatsheet, so that I can edit shortcuts without manually locating the sandbox container path.
4. As a Wisp developer, I want the app bundler to embed minimal App Sandbox entitlements and sign ad-hoc by default, so that any local build runs sandboxed without Xcode or a paid Developer account.
5. As a Wisp developer, I want to pass an optional signing identity to the app bundler, so that local rebuilds keep stable Keychain ACLs and avoid repeated Keychain password prompts.

### Experience
- The `?` cheatsheet includes an "Open Config" button that creates `keybindings.json` with `{}` if missing and opens it in the system default editor, and displays the actual file path (or `keybindings.json`) without collapsing the sandbox container root to `~`.
- Attaching files and saving attachments continue to use standard macOS open and save panels, which grant access only to the files the user picks.
- Existing quiet peripheral status and inline error handling remain unchanged.

## Decisions

### Interfaces
```swift
public enum KeymapLoader {
    public static func defaultConfigURL(
        applicationSupportDirectory: URL? = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL // falls back to homeDirectoryForCurrentUser/Library/Application Support/Wisp/keybindings.json

    public static func load(from url: URL? = nil) -> KeymapLoadResult
}
```

```swift
// Triggered by "Open Config" in the ? cheatsheet
func openKeybindingsConfig(at url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    if !FileManager.default.fileExists(atPath: url.path) {
        try Data("{}\n".utf8).write(to: url)
    }
    NSWorkspace.shared.open(url)
}
```

```bash
codesign --force --deep \
    --entitlements "${ENTITLEMENTS_PLIST}" \
    --sign "${WISP_SIGN_IDENTITY:-"-"}" \
    "${APP_BUNDLE}"
```

### Data model
- Keybindings config moves from `$XDG_CONFIG_HOME/wisp/keybindings.json` (`~/.config/wisp/keybindings.json`) to `Application Support/Wisp/keybindings.json`. When sandboxed, macOS redirects this path to `~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json`.
- Existing app data paths already resolve inside the sandbox container without code changes:
  - SQLite mail cache: `Application Support/Wisp/wisp.sqlite`
  - Attachment cache: `Caches/Wisp/attachments/`
  - Rolling log: `Library/Logs/Wisp/wisp.log`
- No migration of pre-sandbox local files; IMAP servers remain the source of truth for mail state.
- Rejected: security-scoped bookmark to `~/.config/wisp/keybindings.json`, because it adds AppKit and bookmark lifecycle complexity to keymap loading.
- Rejected: temporary sandbox exception entitlements to read old unsandboxed paths, because they weaken sandbox isolation.

### Data flow
- Startup: the app loads keybindings from container `Application Support/Wisp/keybindings.json`; a missing file falls back cleanly to default bindings.
- Editing keybindings: clicking "Open Config" in the `?` cheatsheet creates parent directories and `{}` if missing, then passes the container file URL to `NSWorkspace.shared.open` (brokered by LaunchServices).
- Mail and attachments: outbound IMAP/SMTP connections and optional user-approved remote HTML content use the `network.client` entitlement; attaching and saving files use `NSOpenPanel` and `NSSavePanel` (Powerbox grants access only to the user-selected file, so saving an attachment writes directly to `destinationURL` rather than creating a sibling temp file in the parent directory); opening links and revealing logs use `NSWorkspace`. Powerbox read grants for attached files expire on app quit, so saved drafts with attachments require re-attaching after a restart.

### Technology
- Minimal macOS App Sandbox entitlements plist containing only:
  - `com.apple.security.app-sandbox` = `true`
  - `com.apple.security.network.client` = `true`
  - `com.apple.security.files.user-selected.read-write` = `true`
- Signing: `codesign` embeds the entitlements plist and defaults to ad-hoc signing (`-`), requiring no Apple Developer account. Setting `WISP_SIGN_IDENTITY` signs with a local self-signed Code Signing certificate or Developer ID to keep Keychain ACLs stable across rebuilds.

### Performance
Not relevant: App Sandbox enforcement and reading a small JSON config file at startup add negligible overhead and do not affect sync, storage, or rendering hot paths.

### Delivery
- Deploy order: Not relevant: single local macOS app with no backend services.
- Flag: Not relevant: single-user private repo; sandbox is controlled by entitlements at packaging time.
- Rollback: Revert the entitlements commit and rebuild `build/Wisp.app` via `./scripts/package-app.sh`.
- Repo rules: Follow `AGENTS.md` (toolchain and build constraints, architecture and core principles, documentation, and git/prose conventions). Deliver each `(MR)` step as one scoped commit on branch `feat/app-sandbox` (ticked on that branch before merging to `main`).

## Steps
- [ ] 1. Make keybindings config and attachment saving sandbox-compatible (MR)
  - Done when: Keybindings load from `Application Support/Wisp/keybindings.json` via `KeymapLoader.load(from:)` (with `nil` fallback to `homeDirectoryForCurrentUser/Library/Application Support/Wisp/keybindings.json`); clicking "Open Config" in `?` creates `{}` if absent and opens the file in the default editor; cheatsheet path display does not collapse the sandbox container root to `~`; saving an attachment writes directly to the `NSSavePanel` destination URL without creating sibling temp files; unit tests and docs (`README.md`, `AGENTS.md`) reflect the new config path. Covers user stories 2 and 3.
  - Checks: `swift test --only-use-versions-from-resolved-file`
- [ ] 2. Enable macOS App Sandbox entitlements and configurable signing in the app bundler (MR)
  - Needs: 1
  - Done when: Entitlements plist declares only `com.apple.security.app-sandbox`, `com.apple.security.network.client`, and `com.apple.security.files.user-selected.read-write`; `./scripts/package-app.sh` embeds the entitlements and honors `WISP_SIGN_IDENTITY` (default `-`); `codesign -d --entitlements - build/Wisp.app` shows only those three entitlements; docs are updated. Covers user stories 1, 4, and 5.
  - Checks: `./scripts/package-app.sh && codesign -d --entitlements - build/Wisp.app`
- [ ] 3. Manually verify sandboxed `build/Wisp.app` end to end (manual)
  - Needs: 2
  - Done when: Launching `build/Wisp.app` succeeds under App Sandbox (Activity Monitor shows Sandbox = Yes); IMAP/SMTP sync, Keychain login, attaching a file via open panel, saving an attachment via save panel, opening and editing `keybindings.json` via `?`, and revealing `wisp.log` all work. Covers user stories 1, 2, and 3.
- [ ] 4. Finalize and delete the delta plan (MR)
  - Needs: 1, 2, 3
  - Done when: Useful decisions moved to code comments or the MR description; deferred work has issues; this file deleted.
  - Checks: `swift test --only-use-versions-from-resolved-file && ./scripts/package-app.sh`
