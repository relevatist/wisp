# Roadmap

Planned milestones for Wisp. Scope and ordering may change based on real-world use. See `CHANGELOG.md` for shipped releases.

## v0.3.0 - Calm Compose

Improve daily writing and replying while keeping compose plain, fast, and private.

- **Recipient autocomplete**: Suggest recipients from local SQLite message history (`From`, `To`, `Cc`). Offline, private, keyboard-navigable, and needs no macOS Contacts permission.
- **Per-account signatures**: Plain-text signature configured per account and inserted on compose and reply.
- **Drafts UX**: Debounced autosave while typing and a visible Local Drafts list in the sidebar.
- **Undo send**: Short, configurable delay (off / 5s / 10s) shown quietly in the status bar before SMTP dispatch; canceling reopens the draft.
- **Compose polish**: `Cmd+Return` to send, safe `Esc` (save draft instead of losing edits), cleaner reply quoting, `mailto:` URL handling, and drag-and-drop attachments.

## v0.4.0 - Native Reading and Triage

Add expected macOS-native reading and inbox-triage ergonomics.

- **Quick Look attachments**: Press `Space` to preview attachments inline with `QuickLookUI`.
- **Conversation / thread grouping**: Group replies using `In-Reply-To` and `References` headers.
- **Undo triage**: Undo recent archive, trash, and move actions.
- **Multi-select bulk actions**: Select multiple messages for batch archive, trash, move, or read/star toggles.
- **Trackpad swipe gestures**: Swipe message rows to archive, trash, or toggle read.
- **Shortcut presets**: Built-in choice of Wisp/Gmail or Apple Mail shortcut sets on top of `keybindings.json`.
- **Dark-mode HTML readability**: Improve contrast and legibility of light-themed HTML emails in Dark Mode.

## Later / Under Consideration

- OAuth2 (XOAUTH2) for Gmail and Microsoft 365.
- Microsoft Autodiscover for Exchange and Microsoft 365 custom domains.
- Bidirectional IMAP Drafts folder sync.
- Trusted sender allowlist for remote content.
- Optional Markdown compose (`multipart/alternative`).
- Distribution via Homebrew cask and Developer ID signing/notarization.
- Spotlight search integration.

## Explicitly Out of Scope

- Dock badge counts, OS notification popups, notification sounds, and numeric unread counters (conflicts with Wisp's calm design).
- Cloud relay servers for Snooze, Send Later, or push sync (conflicts with Wisp's zero-server privacy model).
