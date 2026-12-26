<picture>
  <source media="(prefers-color-scheme: dark)" srcset="site/public/logo/wisp-mark-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="site/public/logo/wisp-mark-light.svg">
  <img alt="Wisp" src="site/public/logo/wisp-mark-light.svg" width="96" height="48">
</picture>

# Wisp

[![Latest release](https://img.shields.io/github/v/release/relevatist/wisp)](https://github.com/relevatist/wisp/releases/latest)
[![CI](https://github.com/relevatist/wisp/actions/workflows/ci.yml/badge.svg)](https://github.com/relevatist/wisp/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/macOS-15%2B%20%28Apple%20Silicon%29-black)
[![License](https://img.shields.io/github/license/relevatist/wisp)](LICENSE)

Wisp is a calm, keyboard-first IMAP/SMTP e-mail client for macOS.

Website: [wisp.email](https://wisp.email)

- **Calm:** no Dock badges, no notification popups or sounds, no unread counters. Errors show quietly in the status bar.
- **Private by default:** remote images, styles, fonts, and trackers are blocked. JavaScript is always off.
- **Keyboard-first:** single-key triage, `Cmd+K` command palette, `?` shortcut cheatsheet, custom keybindings.

> Status: pre-1.0 alpha. Expect rough edges.

## Requirements

- macOS 15 or later
- Apple Silicon (`arm64`) for prebuilt releases
- Swift 6 toolchain only if building from source (macOS Command Line Tools are enough; Xcode is not needed)
- An IMAP/SMTP account that accepts password login. Providers such as Gmail and iCloud need an app password. OAuth is not supported yet.

## Install

1. Open the [latest release](https://github.com/relevatist/wisp/releases/latest) and download `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt` into the same directory.
2. Verify the checksum:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

3. Unzip `Wisp-<version>-arm64.zip`, drag `Wisp.app` to `/Applications` (replacing any prior copy), and clear the quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/Wisp.app
```

Prebuilt releases are signed ad hoc (no Developer ID notarization yet), so macOS requires clearing the quarantine attribute before the first launch.

## Build from source

```sh
./scripts/package-app.sh          # debug build -> build/Wisp.app
./scripts/package-app.sh release  # release build
open build/Wisp.app
```

The script builds with SwiftPM, embeds macOS App Sandbox entitlements (`scripts/Wisp.entitlements`), and signs the bundle ad hoc by default.

Ad-hoc signatures change on every rebuild, which can trigger repeated Keychain password prompts. To avoid that, create a local self-signed Code Signing certificate in Keychain Access and set `WISP_SIGN_IDENTITY`:

```sh
WISP_SIGN_IDENTITY="Wisp Local" ./scripts/package-app.sh
```

## First use

1. Open Wisp and click **Add Account** (or open **Settings** with `Cmd+,`).
2. Leave **Provider** on **Auto-detect** and enter your display name and email address.
   - **Built-in presets:** Gmail, iCloud Mail, Fastmail, Yahoo Mail, and Proton Mail Bridge fill their server settings and Sent folder option automatically. You can also choose a provider directly from the **Provider** menu.
   - **Custom domains:** Wisp probes your domain for HTTPS autoconfig XML (`autoconfig.<domain>` and `/.well-known/autoconfig`), then RFC 6186 DNS SRV records (`_imaps._tcp`, `_submissions._tcp`, `_submission._tcp`), then DNS MX records matched against known providers. Wisp does not query third-party central databases, so your domain stays private.
3. Enter your password. For presets that require an app password (or a Bridge password for Proton Mail Bridge), Wisp shows inline guidance and a **Setup instructions** link under the password field.
4. If discovery misses, or if you pick **Custom**, **Server Settings** expands so you can enter or adjust IMAP/SMTP hosts, ports, security modes, and Sent folder append manually:
   - IMAP: IMAPS (port 993) or STARTTLS (port 143).
   - SMTP: SMTPS (port 465) or STARTTLS (port 587).
5. Click **Test Connection**, then **Add Account**. If the connection test fails, **Server Settings** expands automatically.

Wisp syncs recent mail first, then backfills older mail in the background. It checks for new mail every 5 minutes. Press `Cmd+R` to refresh now.

## Keyboard shortcuts

Press `?` in the app to see the active shortcuts.

| Key | Command | Key | Command |
| --- | --- | --- | --- |
| `j` / `k` | Next / previous message | `c` | Compose |
| `g i` | Go to Inbox | `r` | Reply |
| `/` | Search messages | `a` | Reply all |
| `e` | Archive | `f` | Forward |
| `#` or `Delete` | Trash | `Cmd+K` | Command palette |
| `u` | Toggle read / unread | `?` | Keyboard shortcuts |
| `s` | Toggle star | `Cmd+R` | Refresh mail |
| `v` | Move to folder | `Esc` | Dismiss / clear |

### Custom keybindings

Press `?` in Wisp and click **Open Config** to create and open `keybindings.json` (`~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json`). List only the commands you want to change. A value is one chord or a list of chords. An empty list unbinds the command.

```json
{
  "archive": ["y", "e"],
  "toggleStar": "cmd+shift+s",
  "trash": []
}
```

- Modifiers: `cmd`, `shift`, `opt`, `ctrl`, joined with `+`.
- Sequences: separate keys with a space, for example `"g i"`.
- Named keys: `esc`, `delete`, `return`, `tab`, `space`, `up`, `down`, `left`, `right`.
- Command names: `nextMessage`, `previousMessage`, `goToInbox`, `focusSearch`, `archive`, `trash`, `toggleRead`, `toggleStar`, `moveToFolder`, `compose`, `reply`, `replyAll`, `forward`, `openCommandPalette`, `showCheatsheet`, `refresh`, `dismiss`.

Restart Wisp after you edit the file. If an override conflicts with a default, the override wins. Invalid entries are skipped and shown in a banner.

## Privacy

When you open a message, Wisp blocks all remote content. If a message has remote content, a banner shows **Load Remote Content**. This choice applies to that message only and is not saved.

## Where Wisp stores data

When running `Wisp.app`, macOS App Sandbox stores app data inside `~/Library/Containers/com.relevatist.wisp/Data/`:

| Data | Location |
| --- | --- |
| Passwords | macOS Keychain |
| Mail cache (SQLite) | `~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/wisp.sqlite` |
| Downloaded attachments | `~/Library/Containers/com.relevatist.wisp/Data/Library/Caches/Wisp/attachments/` |
| Logs | `~/Library/Containers/com.relevatist.wisp/Data/Library/Logs/Wisp/wisp.log` |
| Keybindings | `~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json` |

The server is the source of truth. You can delete the mail cache, and Wisp downloads your mail again on the next sync. Logs never contain passwords or message bodies.

## Troubleshooting

- **Sync errors:** click the error in the status bar to see details, copy them, or reveal the log file.
- **Connection test fails:** check host, port, and security mode. Most failures come from a port and mode that do not match (for example, port 993 with STARTTLS).
- **Live logs:** `log stream --predicate 'subsystem == "com.relevatist.wisp"'`

## Development

```sh
swift build --only-use-versions-from-resolved-file
swift test --only-use-versions-from-resolved-file
./scripts/audit-deps.sh
```

| Path | Contents |
| --- | --- |
| `Sources/WispCore/` | Core library: IMAP/SMTP, MIME, SQLite storage, sync, keymap, models |
| `Sources/Wisp/` | SwiftUI app |
| `Tests/WispTests/` | Unit and protocol tests for `WispCore` |
| `scripts/package-app.sh` | App bundler (enforces `Package.resolved` pins, embeds entitlements, signs) |
| `scripts/Wisp.entitlements` | macOS App Sandbox entitlements for `Wisp.app` |
| `scripts/audit-deps.sh` | Dependency pin, owner, and manifest audit |

Documentation (also published at [wisp.email/docs](https://wisp.email/docs/)):

- [Getting started](docs/tutorials/getting-started.md)
- [Keyboard shortcuts](docs/reference/keyboard-shortcuts.md)
- [Data, privacy, and troubleshooting](docs/reference/data-and-privacy.md)
- [How to update dependencies safely](docs/how-to/update-dependencies.md)
- [How to cut a release](docs/how-to/cut-a-release.md)
- [AGENTS.md](AGENTS.md)

## License

Copyright 2026 Relevatist Inc.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
