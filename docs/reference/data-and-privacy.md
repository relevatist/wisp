---
title: Data, privacy, and troubleshooting
description: Remote content blocking, calm defaults, sandboxed storage locations, and troubleshooting steps.
order: 2
---

This page describes what Wisp blocks by default, where it stores local data, and how to diagnose connection or sync issues.

## Privacy defaults

- **Remote content is blocked by default.** Remote images, stylesheets, fonts, and tracking pixels are blocked when you open a message.
- **Per-message override only.** If a message contains remote content, a banner displays **Load Remote Content**. Choosing it applies to that message only and is not saved.
- **JavaScript is always off.** HTML message views do not execute JavaScript.
- **Credentials stay in Keychain.** Account passwords are stored in macOS Keychain, never in SQLite or config files.

## Calm defaults

- No Dock badge counts.
- No OS notification popups or notification sounds.
- No numeric unread counters in the sidebar.
- Errors display quietly in the status bar instead of modal popups.

## Storage locations

When running `build/Wisp.app`, macOS App Sandbox stores app data inside `~/Library/Containers/com.relevatist.wisp/Data/`.

| Data | Location |
| --- | --- |
| Passwords | macOS Keychain |
| Mail cache (SQLite) | `~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/wisp.sqlite` |
| Downloaded attachments | `~/Library/Containers/com.relevatist.wisp/Data/Library/Caches/Wisp/attachments/` |
| Logs | `~/Library/Containers/com.relevatist.wisp/Data/Library/Logs/Wisp/wisp.log` |
| Keybindings | `~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json` |

The mail server is the source of truth. If you delete `wisp.sqlite`, Wisp downloads your mail again on the next sync. Logs never contain passwords or message bodies.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Sync errors | Click the error in the status bar to view details, copy them, or reveal `wisp.log`. |
| Connection test fails | Check the server host, port, and security mode. Most failures come from a mismatched port and mode (for example, port 993 with STARTTLS). |
| Repeated Keychain prompts after rebuilding | Ad-hoc signatures change on every rebuild. Sign with a local self-signed certificate using `WISP_SIGN_IDENTITY`. See [Getting started](../tutorials/getting-started.md). |
| Invalid keybinding ignored | Check the banner message and compare against [Keyboard shortcuts](../reference/keyboard-shortcuts.md). Restart Wisp after edits. |

### Live logs

Stream live logs from macOS unified logging:

```sh
log stream --predicate 'subsystem == "com.relevatist.wisp"'
```
