# Roadmap

Planned milestones for Wisp after v0.1.0. Scope and ordering may change based on real-world use.

## v0.2.0 - Effortless Setup

Status: implemented, ready for the `v0.2.0` release.

Make adding an IMAP/SMTP account fast and reliable without requiring OAuth2 app registration.

- [x] **Built-in provider presets**: Detect major providers (Gmail, iCloud Mail, Fastmail, Yahoo Mail, Proton Mail Bridge) from the email domain or Provider menu and auto-fill IMAP/SMTP hosts, ports, security modes, and `appendToSent`.
- [x] **Automatic server discovery**: For custom domains, look up domain-hosted Mozilla autoconfig XML (`https://autoconfig.<domain>/mail/config-v1.1.xml` and `https://<domain>/.well-known/autoconfig/mail/config-v1.1.xml`), RFC 6186 DNS SRV records (`_imaps._tcp`, `_submissions._tcp`, `_submission._tcp`), and DNS MX provider matches. Do not query third-party central databases so the user's domain stays private. Fall back cleanly to collapsible manual **Server Settings**.
- [x] **Inline app-password guidance**: Show provider-specific setup instructions and a direct link to the provider's app-password (or Bridge password) page inside the Add Account sheet.

Deferred from v0.2.0 (see **Later / Under Consideration** below): OAuth2 (XOAUTH2) and Microsoft Autodiscover.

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
