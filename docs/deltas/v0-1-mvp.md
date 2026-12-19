---
status: active
---
# Wisp v0.1 MVP

## Goal
Build v0.1 (alpha MVP) of Wisp, a lightweight, calm, keyboard-first native macOS e-mail client for multiple standard IMAP and SMTP accounts.

Core principles:
- Calm software: no Dock badge counts, no OS notification popups or sounds, no loud sidebar unread counters (subtle unread dot only), and no modal error popups interrupting reading (peripheral status and inline errors only).
- Privacy by default: block all remote images, stylesheets, fonts, media, tracking pixels, and external resources when opening messages; require an explicit per-message user action to load remote content.
- Keyboard-first: expose all major navigation and triage actions through familiar single-key defaults, a `Cmd+K` command palette, and a `?` cheatsheet, backed by user-configurable keybindings.

Out of scope: conversation threading, rich-text/HTML composer, OAuth2 (`XOAUTH2`), IMAP `IDLE` push, IMAP Drafts sync, offline outbox queue, iCloud sync of settings or keybindings, Contacts/Calendar, rules/filters, snooze/send-later/undo-send, signatures, in-app shortcut editor UI, and Developer ID signing, notarization, or DMG distribution.

## Users

### Jobs to be done
- Daily email reader: triage, read, search, and reply to email across multiple accounts quickly from the keyboard without visual clutter or privacy leaks.
- Developer: build, test, and iterate cleanly with SwiftPM and macOS Command Line Tools under explicit repo rules in `AGENTS.md`.

### User stories
1. As a daily email reader, I want to add, edit, test, and remove multiple IMAP/SMTP accounts with passwords stored in macOS Keychain, so that I can manage all my mail in one app securely.
2. As a daily email reader, I want to switch between accounts, browse standard and custom folders, and view a Unified Inbox, so that I can scan mail without losing context.
3. As a daily email reader, I want to read plain-text and sanitized HTML messages with remote resources blocked by default and a per-message opt-in to load them, so that reading mail never leaks tracking data.
4. As a daily email reader, I want to view and save received attachments and attach local files when composing, so that I can handle everyday file exchanges.
5. As a daily email reader, I want to compose, reply, reply all, and forward in plain text with local draft preservation on send failure, so that I never lose what I wrote.
6. As a daily email reader, I want to archive, delete/trash, mark read/unread, star/flag, and move messages with immediate UI feedback, so that triage feels instant.
7. As a daily email reader, I want to search synced messages locally by sender, subject, and body, so that I can find messages quickly without waiting on the server.
8. As a daily email reader, I want to drive all major actions with keyboard shortcuts, a `Cmd+K` command palette, and `?` help, and override shortcuts in `~/.config/wisp/keybindings.json`, so that I can work without the mouse.
9. As a developer, I want a SwiftPM build, an ad-hoc `Wisp.app` packaging script, and repo rules in `AGENTS.md`, so that every step builds and tests reliably with Command Line Tools.

### Experience
- Simplified Airmail-style 3-pane collapsible layout: sidebar (Unified Inbox, accounts, folders), flat 2-line message list (sender, subject/snippet, date, subtle unread dot), and reading pane, plus a focused plain-text compose window/sheet.
- Calm defaults: no Dock badges, no OS notifications, no numeric unread badges, and a quiet peripheral status banner for sync or triage errors.
- Default Gmail/Superhuman-style shortcuts: `j`/`k` (next/prev), `e` (archive), `#`/`Delete` (trash), `u` (toggle read), `s` (star), `v` (move), `c` (compose), `r` (reply), `a` (reply all), `f` (forward), `/` (search), `g i` (go to Inbox), `Cmd+K` (command palette), `?` (cheatsheet), `Esc` (dismiss/unfocus).

## Decisions

### Interfaces

```swift
protocol IMAPClient: Sendable {
    func listMailboxes() async throws -> [RemoteMailbox]
    func mailboxStatus(mailbox: String) async throws -> MailboxStatus
    func fetchEnvelopes(mailbox: String, uidRange: ClosedRange<UInt32>) async throws -> (uidValidity: UInt32, envelopes: [RemoteEnvelope])
    func fetchBody(mailbox: String, uid: UInt32) async throws -> ParsedBody
    func fetchAttachment(mailbox: String, uid: UInt32, partId: String) async throws -> Data
    func storeFlags(mailbox: String, uids: [UInt32], add: MessageFlags, remove: MessageFlags) async throws
    func move(mailbox: String, uids: [UInt32], to destination: String) async throws
    func delete(mailbox: String, uids: [UInt32]) async throws
    func append(mailbox: String, rawMessage: Data, flags: MessageFlags) async throws
}

protocol SMTPClient: Sendable {
    func send(_ message: OutgoingMIMEMessage) async throws
}

protocol MailStore: Sendable {
    func upsertMailboxes(_ mailboxes: [Mailbox], accountId: UUID) async throws
    func upsertMessages(_ messages: [Message]) async throws
    func saveBody(messageId: Int64, plain: String?, html: String?, attachments: [Attachment]) async throws
    func updateMessageFlags(id: Int64, isRead: Bool?, isStarred: Bool?) async throws
    func search(query: String, accountId: UUID?) async throws -> [Message]
    func saveDraft(_ draft: Draft) async throws -> Draft
    func deleteDraft(id: Int64) async throws
    func observeMessages(scope: MailboxScope) -> AsyncThrowingStream<[Message], Error>
}

enum AppCommand: String, CaseIterable, Codable, Sendable {
    case nextMessage, previousMessage, archive, trash, toggleRead, toggleStar
    case moveToFolder, compose, reply, replyAll, forward, focusSearch, goToInbox
    case openCommandPalette, showCheatsheet, refresh, dismiss
}

struct Keymap: Sendable {
    func command(for chord: KeyChord) -> AppCommand?
    func chord(for command: AppCommand) -> KeyChord?
}
```

- `CommandRegistry` owns metadata (title, category, default `KeyChord`) for every `AppCommand` as the single source of truth for shortcut dispatch, `Cmd+K` palette, and `?` cheatsheet.
- User keybinding overrides live in a sparse JSON file at `~/.config/wisp/keybindings.json` (respecting `XDG_CONFIG_HOME`), mapping command raw values to chord strings. Missing entries fall back to defaults; invalid entries are ignored with a quiet peripheral warning.
- Rejected: TOML config file, because it adds a parser dependency when `Codable` JSON is built into Swift.

### Data model
SQLite database at `~/Library/Application Support/Wisp/wisp.sqlite` managed with forward-only GRDB migrations.

- `Account` (local-owned in SQLite): `id`, `displayName`, `email`, `imapHost`, `imapPort`, `imapSecurity`, `smtpHost`, `smtpPort`, `smtpSecurity`, `username`, `appendToSent` (per-account toggle for providers like Gmail that auto-save sent mail). Passwords are stored in macOS Keychain keyed by `account.id`, never in SQLite.
- `Mailbox` (IMAP-owned cache): `id`, `accountId`, `imapName`, `role` (resolved via IMAP `SPECIAL-USE` with folder-name fallback), `uidValidity`, `lastSyncedUid`, `lowestSyncedUid`.
- `Message` (IMAP-owned cache): `id`, `accountId`, `mailboxId`, `uid` (unique `(mailboxId, uid)`), `messageIdHeader`, `from`, `to`, `cc`, `subject`, `snippet`, `date`, `isRead`, `isStarred`, `hasAttachments`, lazy `plainBody`, lazy `htmlBody`.
- `Attachment` (IMAP-owned cache): `id`, `messageId`, `partId`, `filename`, `mimeType`, `sizeBytes`, nullable `localPath` pointing into `~/Library/Caches/Wisp/attachments/`.
- `Draft` (local-only in SQLite for v0.1): `id`, `accountId`, `to`, `cc`, `bcc`, `subject`, `plainBody`, `attachmentPaths`, `inReplyTo`, `updatedAt`.
- `messages_fts` (SQLite FTS5 virtual table): indexes `subject`, sender (`from`), and `plainBody` for local search.
- Rejected: Syncing the SQLite cache over iCloud, because IMAP is already the sync layer for mail; iCloud KVS/CloudKit + synchronizable Keychain for settings and credentials can be added later without changing GRDB.

### Data flow
- **Background sync**: `SyncEngine` runs quiet periodic polling per account (default every 5 minutes) plus manual refresh. For each mailbox it checks `UIDVALIDITY` (resetting local mailbox cache on mismatch), fetches new envelopes and flags, and writes them to `MailStore`. SwiftUI views subscribe to reactive GRDB streams from `MailStore`.
- **On-demand content**: Selecting a message without a cached body triggers an interactive IMAP body fetch and MIME parse, then saves `plainBody`, `htmlBody`, and `Attachment` metadata to `MailStore`. Opening or saving an attachment fetches its MIME part on demand and caches it under `~/Library/Caches/Wisp/attachments/`.
- **Optimistic triage**: Triage actions (archive, trash, read/unread, star, move) update `MailStore` immediately and enqueue a mutation on a per-account serial IMAP queue. Transient errors retry 3 times with backoff; on final failure, `SyncEngine` reverts the local SQLite state and posts a quiet non-modal status banner.
- **Sending mail**: Compose saves a local `Draft` in `MailStore`. Sending builds an RFC 5322 MIME message and sends it via `SMTPClient`; if `account.appendToSent` is enabled, it appends the raw message to the IMAP Sent mailbox, then deletes the local draft. On failure, the draft stays intact and the compose view shows an inline error for manual retry.
- Rejected: IMAP `IDLE` in v0.1, because sleep/wake socket lifecycle adds complexity while periodic polling is simpler and calmer.
- Rejected: Offline outbox queue in v0.1, because local draft preservation with manual retry is enough for alpha.

### Technology
- **Language & UI**: Swift + SwiftUI targeting macOS 15+, with targeted AppKit bridges (`NSEvent` local monitor for single-key and chord dispatch; `WKWebView` via `NSViewRepresentable` for isolated HTML rendering).
- **Build & packaging**: Swift Package Manager (`Package.swift`) built with Command Line Tools, plus a local packaging script that assembles an ad-hoc-signed `Wisp.app`.
- **Mail stack**: `swift-nio-imap` + `swift-nio-transport-services` (native `Network.framework` TLS) for IMAP (IMAPS 993 and STARTTLS), a small native Swift SMTP client (SMTPS 465 and STARTTLS 587), and a focused RFC 5322/MIME parser and builder. Authentication uses password or app-password over TLS (`AUTH PLAIN`/`LOGIN`).
- **Storage & secrets**: `GRDB.swift` (SQLite + FTS5) and macOS Keychain (`Security.framework`).
- Rejected: `MailCore2`, because legacy C++/ObjC dependencies add SwiftPM build friction.
- Rejected: `SwiftData`, because it gives less control over FTS5 and off-main-actor sync writes.
- Rejected: Pure AppKit or `.xcodeproj`, because it adds boilerplate and merge friction and `xcodebuild` is not active in the local environment.

### Performance
- Keep all IMAP/SMTP I/O, MIME parsing, and SQLite writes off `@MainActor`.
- Progressive two-phase envelope sync: fetch the newest 200 envelopes per mailbox first (Inbox prioritized), then run resumable low-priority backfill in ~500-envelope batches tracked by `lowestSyncedUid`, yielding to interactive IMAP work (body fetch, triage, send).
- Fetch envelopes only during backfill; fetch message bodies and attachments lazily on user open.
- Render HTML in a JavaScript-disabled `WKWebView` that blocks all remote subresources (images, CSS, fonts, media) by default via strict content-blocking and navigation policy.

### Delivery
- Deploy order: Local ad-hoc-signed `Wisp.app` bundle built via SwiftPM and the packaging script; no backend services. Develop and commit all v0.1 steps sequentially on `feat/mvp` (one commit per step) rather than separate MRs, then merge `feat/mvp` to `main` when complete. For this greenfield MVP, step ticks on `feat/mvp` satisfy `Needs:` until the final merge to `main`.
- Flag: Not relevant: greenfield desktop alpha with no existing users or staged rollout.
- Rollback: Not relevant: local desktop alpha; IMAP holds the source of truth, so reverting means running an earlier build or clearing the local cache.
- Repo rules: None exist yet; Step 1 creates `AGENTS.md` to record Command Line Tools / SwiftPM constraints (`xcodebuild` not active), build/test commands, calm and privacy-by-default rules, and commit/branch conventions.

## Steps
- [ ] 1. Scaffold SwiftPM project, `Wisp.app` bundler, and `AGENTS.md` (MR)
  - Done when: `Package.swift` targets macOS 15+ with core dependencies (`swift-nio-imap`, `swift-nio-transport-services`, `GRDB.swift`), the packaging script produces a launchable ad-hoc-signed `Wisp.app` with an empty window, and `AGENTS.md` documents repo rules and build/test commands (story 9).
  - Checks: `swift build && swift test && ./scripts/package-app.sh`
- [ ] 2. Local storage (`MailStore`), Keychain secrets, and FTS5 search (MR)
  - Needs: 1
  - Done when: GRDB migrations create all tables and `messages_fts`, `MailStore` supports reactive observations and FTS5 search over sender/subject/body, Keychain wrapper stores/reads/deletes account passwords by `account.id`, and unit tests pass (stories 1, 7).
  - Checks: `swift test`
- [ ] 3. MIME parser/builder and IMAP/SMTP transport clients (MR)
  - Needs: 1
  - Done when: RFC 5322/MIME parser extracts plain/HTML bodies and attachment parts, MIME builder creates plain-text messages with attachments, `IMAPClient` and `SMTPClient` support IMAPS/STARTTLS and SMTPS/STARTTLS with `AUTH PLAIN`/`LOGIN`, and unit/protocol tests pass (stories 1, 3, 4, 5).
  - Checks: `swift test`
- [ ] 4. Sync engine and multi-account onboarding (MR)
  - Needs: 2, 3
  - Done when: users can add, edit, test connection, and remove multiple accounts; `SyncEngine` discovers mailboxes (`SPECIAL-USE` + fallback), runs progressive sync (newest 200 first, then ~500-envelope backfill yielding to interactive work), handles `UIDVALIDITY` resets, and supports manual refresh plus 5-minute periodic polling without notifications or Dock badges (stories 1, 2).
  - Checks: `swift build && swift test`
- [ ] 5. Calm 3-pane reading UI, privacy-safe HTML viewer, attachments, and search (MR)
  - Needs: 4
  - Done when: 3-pane collapsible UI shows Unified Inbox, accounts, folders, flat 2-line message list with subtle unread dots, and reading pane; plain-text and sanitized HTML messages load on demand on selection, with HTML rendered in JS-disabled `WKWebView` blocking all remote resources by default plus a per-message opt-in button; attachments view/save on demand; local FTS5 search filters messages (stories 2, 3, 4, 7).
  - Checks: `swift build && swift test`
- [ ] 6. Optimistic triage actions and plain-text compose/reply/forward (MR)
  - Needs: 4, 5
  - Done when: archive, trash, read/unread, star, and move update SQLite optimistically and replay via per-account serial IMAP queue with 3x backoff retry and quiet revert banner on failure; compose, reply, reply all, and forward support attachments, direct SMTP send, optional Sent append, and local draft preservation on error (stories 4, 5, 6).
  - Checks: `swift build && swift test`
- [ ] 7. Keyboard command system, configurable `keybindings.json`, and command palette (MR)
  - Needs: 5, 6
  - Done when: `CommandRegistry` and `Keymap` drive all default single-key and chord shortcuts (`j`/`k`, `e`, `#`/`Delete`, `u`, `s`, `v`, `c`, `r`, `a`, `f`, `/`, `g i`, `Cmd+K`, `?`, `Esc`), `Cmd+K` palette and `?` cheatsheet reflect active bindings, and `~/.config/wisp/keybindings.json` overrides work with quiet warnings on invalid entries (story 8).
  - Checks: `swift build && swift test`
- [ ] 8. End-to-end alpha QA with real multi-account IMAP/SMTP servers (manual)
  - Needs: 7
  - Done when: packaged `Wisp.app` is exercised against at least two real IMAP/SMTP accounts (including a Gmail-style auto-Sent provider and a standard provider) verifying onboarding, Unified Inbox, remote-content blocking and opt-in, attachments, triage revert/sync, compose/reply/forward, search, and custom `keybindings.json`, with all findings recorded.
- [ ] 9. Address QA findings and finalize v0.1 plan (MR)
  - Needs: 1, 2, 3, 4, 5, 6, 7, 8
  - Done when: all blocking QA findings from step 8 are fixed and verified in `Wisp.app`; useful decisions moved to code comments or the MR description; deferred work has issues; this file deleted.
  - Checks: `swift build && swift test && ./scripts/package-app.sh`
