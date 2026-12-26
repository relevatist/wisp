# Changelog

All notable changes to Wisp are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-26

### Added

- Built-in provider presets (Gmail, iCloud Mail, Fastmail, Yahoo Mail, Proton Mail Bridge) with a **Provider** menu (`Auto-detect`, built-in presets, `Custom`) in the Add Account sheet.
- Privacy-preserving automatic server discovery for custom domains using HTTPS autoconfig XML, RFC 6186 DNS SRV records, and DNS MX provider matching without querying third-party central databases.
- Inline app-password and Bridge password guidance with official setup links under the Password field, tailored password placeholders, and collapsible **Server Settings** that expand automatically on discovery miss, `Custom` selection, connection-test failure, or when editing an existing account.
- Sanitized `.autoconfig` logging for discovery source and failure categories without recording passwords or full email addresses.

## [0.1.0] - 2026-12-26

### Added

- Calm macOS 15+ IMAP/SMTP email client with no Dock badges, no notification popups or sounds, no numeric unread counters, and quiet status-bar errors.
- Support for IMAPS (993) and STARTTLS (143) for IMAP, and SMTPS (465) and STARTTLS (587) for SMTP, with connection testing and optional Sent folder append.
- Incremental mail sync with recent messages first, background backfill, 5-minute refresh, and manual refresh (`Cmd+R`).
- Privacy-by-default HTML rendering that blocks remote images, styles, fonts, media, and trackers, disables JavaScript, and offers per-message remote content loading.
- Keyboard-first triage (`j`/`k`, `g i`, `/`, `e`, `#`/`Delete`, `u`, `s`, `v`, `c`, `r`, `a`, `f`, `Esc`), `Cmd+K` command palette, `?` shortcut cheatsheet, and sparse overrides in `keybindings.json`.
- Local SQLite mail cache, attachment cache, structured logs without passwords or message bodies, and macOS Keychain password storage.
- App Sandbox packaging via `scripts/package-app.sh` with `VERSION`-driven metadata, reproducible `Package.resolved` pin enforcement, and Apple Silicon (`arm64`) release `.zip` and `SHA256SUMS.txt` outputs.
- Dependency pin, owner, and manifest audit script (`scripts/audit-deps.sh`).
