---
title: Cut a release
description: Tag a verified macOS release, smoke-test the draft GitHub Release artifacts, and publish it.
order: 2
---

Use this procedure to cut a new Wisp release on GitHub Releases.

## Prerequisites

- Your local `main` branch is up to date with `origin/main`.
- Your working tree is clean (`git status` reports no uncommitted changes).
- `VERSION` and `CHANGELOG.md` are present at the repository root.
- You have push access to `main` and tags on GitHub.

Wisp releases are currently signed ad hoc (`-`) because there is no Apple Developer Program account yet.

## 1. Update VERSION and CHANGELOG.md

1. Set `VERSION` to the new Semantic Versioning string with no leading `v` (for example, `0.1.1` or `0.2.0-rc.1`).
2. In `CHANGELOG.md`, move entries from `## [Unreleased]` to a new `## [<version>] - YYYY-MM-DD` section and keep an empty `## [Unreleased]` heading above it.
3. Verify the change and commit it to `main`:

```sh
git add VERSION CHANGELOG.md
git commit -m "release: prepare v<version>"
git push origin main
```

If you updated SwiftPM dependencies before cutting the release, follow [Update dependencies safely](update-dependencies.md) first.

## 2. Tag and push

Create and push the matching `v`-prefixed tag from the commit on `main`:

```sh
git tag -a v<version> -m "Wisp v<version>"
git push origin v<version>
```

Any tag containing a hyphen (such as `v0.2.0-alpha.1` or `v0.2.0-rc.1`) is marked as a pre-release automatically by the release workflow.

## 3. Wait for the release workflow

Pushing a `v*` tag triggers the GitHub Actions release workflow on macOS (`arm64`). It:

1. Validates that `VERSION` matches the tag without `v` and that `CHANGELOG.md` has a `## [<version>]` section.
2. Resolves dependencies from `Package.resolved`, runs `./scripts/audit-deps.sh`, and runs `swift test`.
3. Runs `./scripts/package-app.sh release`, verifies `codesign`, App Sandbox entitlements, and `Info.plist` version strings, and produces `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt`.
4. Creates a draft GitHub Release with the extracted changelog section, install instructions, and attached artifacts.

If any step fails, the workflow stops before creating a release.

## 4. Smoke-test the draft release

Open the draft release in GitHub Releases, download `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt` into the same directory, and verify them locally:

```sh
shasum -a 256 -c SHA256SUMS.txt
ditto -x -k Wisp-<version>-arm64.zip .
xattr -dr com.apple.quarantine Wisp.app
open Wisp.app
```

Confirm that:

1. `shasum -a 256 -c SHA256SUMS.txt` prints `OK`.
2. **Wisp > About Wisp** shows the expected `Version <version> (<build>)`.
3. Basic startup works without unexpected errors.

Once the checks pass, click **Publish release** on GitHub.

## Rollback and failure recovery

### Before publishing

If CI fails or smoke-testing finds a problem before you publish:

1. Delete the draft GitHub Release (if one was created).
2. Fix the issue on `main` and push the fix.
3. Delete the unpublished tag locally and remotely, then recreate and push it on the fixed commit:

```sh
git tag -d v<version>
git push origin :refs/tags/v<version>
git tag -a v<version> -m "Wisp v<version>"
git push origin v<version>
```

### After publishing

Once a release is published, keep the SemVer tag immutable:

1. Do not delete or move the published `v<version>` tag.
2. Edit the GitHub Release notes to warn users about the issue.
3. Fix the issue on `main` and cut a new patch release (for example, `v0.1.1`).
