---
title: Getting started
description: Build Wisp from source on macOS and add your first IMAP/SMTP account.
order: 1
---

This tutorial walks through building Wisp on macOS, launching the app bundle, and connecting your first IMAP/SMTP account.

Wisp is currently in v0.1 alpha. Expect rough edges.

## Before you begin

Make sure you have:

- macOS 15 or later
- Swift 6 toolchain (macOS Command Line Tools are enough; Xcode is not needed)
- An IMAP/SMTP account that accepts password login. Providers such as Gmail and iCloud need an app password. OAuth is not supported yet.

## Build and run Wisp

1. From the repository root, run the packaging script to build `build/Wisp.app`:

```sh
./scripts/package-app.sh
```

To build a release bundle instead, pass `release`:

```sh
./scripts/package-app.sh release
```

The script builds with SwiftPM, embeds macOS App Sandbox entitlements (`scripts/Wisp.entitlements`), and signs the bundle ad hoc by default.

2. Launch the app:

```sh
open build/Wisp.app
```

If you rebuild often, ad-hoc signatures change on every rebuild and can trigger repeated Keychain password prompts. To avoid that, create a local self-signed Code Signing certificate in Keychain Access and set `WISP_SIGN_IDENTITY`:

```sh
WISP_SIGN_IDENTITY="Wisp Local" ./scripts/package-app.sh
```

## Add your first account

1. Open Wisp and click **Add Account** (or open **Settings** with `Cmd+,`).
2. Enter your identity, password, and IMAP and SMTP server details:
   - IMAP: IMAPS (port 993) or STARTTLS (port 143).
   - SMTP: SMTPS (port 465) or STARTTLS (port 587).
3. Click **Test Connection** to verify both servers.
4. Click **Add Account**.
5. For Gmail and other providers that save sent mail automatically, turn off **Append sent messages to IMAP Sent folder**.

## Wait for initial sync

Wisp syncs recent mail first, then backfills older mail in the background. It checks for new mail every 5 minutes. Press `Cmd+R` to refresh now.

If the connection test fails or a sync error appears in the status bar, see [Data, privacy, and troubleshooting](../reference/data-and-privacy.md).

## Next steps

- Look up default keys and customize `keybindings.json` in [Keyboard shortcuts](../reference/keyboard-shortcuts.md).
- Review remote content blocking, storage locations, and logs in [Data, privacy, and troubleshooting](../reference/data-and-privacy.md).
