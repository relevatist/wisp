---
title: Getting started
description: Install Wisp on macOS (from a prebuilt release or from source) and add your first IMAP/SMTP account.
order: 1
---

This tutorial walks through installing Wisp on macOS, launching the app, and connecting your first IMAP/SMTP account.

Wisp is currently in pre-1.0 alpha. Expect rough edges.

## Before you begin

Make sure you have:

- macOS 15 or later
- Apple Silicon (`arm64`) for prebuilt releases
- Swift 6 toolchain only if building from source (macOS Command Line Tools are enough; Xcode is not needed)
- An IMAP/SMTP account that accepts password login. Providers such as Gmail and iCloud need an app password. OAuth is not supported yet.

## Install a prebuilt release

1. Open the [latest release](https://github.com/relevatist/wisp/releases/latest) on GitHub and download `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt` into the same directory.
2. Verify the SHA-256 checksum:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

Confirm that the output ends with `OK`.

3. Unzip `Wisp-<version>-arm64.zip` and drag `Wisp.app` to `/Applications` (replacing any previous copy if you are upgrading).
4. Clear the macOS quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/Wisp.app
```

Prebuilt releases are signed ad hoc (no Developer ID notarization yet), so macOS blocks the app until you remove the quarantine attribute.

5. Open `/Applications/Wisp.app`.

## Build from source

As an alternative to the prebuilt release, you can build `build/Wisp.app` locally:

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
2. Leave **Provider** set to **Auto-detect** (default) and enter your display name and email address.
   - For Gmail, iCloud Mail, Fastmail, Yahoo Mail, and Proton Mail Bridge, Wisp applies the built-in server settings and Sent folder option immediately.
   - You can also select a provider directly from the **Provider** menu.
   - For custom domains, Wisp waits briefly and checks your domain for HTTPS autoconfig XML, RFC 6186 DNS SRV records, and DNS MX provider matches. It does not query third-party central databases.
3. Check the caption under your email address:
   - If Wisp finds your settings, **Server Settings** stays collapsed. Expand it only if you want to review or override the server values.
   - If Wisp cannot detect your settings, **Server Settings** expands automatically so you can enter them yourself.
4. Enter your password:
   - For Gmail, iCloud Mail, Fastmail, and Yahoo Mail, create an app password using the **Setup instructions** link shown under **Password**.
   - For Proton Mail Bridge, enter the Bridge password shown in the Proton Mail Bridge app (also linked under **Password**).
5. If you need manual setup (or selected **Custom** in the **Provider** menu), fill in **Server Settings**:
   - IMAP: IMAPS (port 993) or STARTTLS (port 143).
   - SMTP: SMTPS (port 465) or STARTTLS (port 587).
   - Turn off **Append sent messages to IMAP Sent folder** if your provider saves outgoing mail in Sent automatically.
6. Click **Test Connection** to verify both servers. If the test fails, **Server Settings** expands so you can adjust hosts, ports, or security modes.
7. Click **Add Account**.

## Wait for initial sync

Wisp syncs recent mail first, then backfills older mail in the background. It checks for new mail every 5 minutes. Press `Cmd+R` to refresh now.

If the connection test fails or a sync error appears in the status bar, see [Data, privacy, and troubleshooting](../reference/data-and-privacy.md).

## Next steps

- Look up default keys and customize `keybindings.json` in [Keyboard shortcuts](../reference/keyboard-shortcuts.md).
- Review remote content blocking, storage locations, and logs in [Data, privacy, and troubleshooting](../reference/data-and-privacy.md).
