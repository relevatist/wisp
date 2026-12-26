---
status: active
---
# Versioning and release

## Goal

Establish a reproducible Semantic Versioning and GitHub Releases workflow for Wisp so maintainers can cut verified macOS releases from git and macOS users can install and upgrade prebuilt binaries without building from source.

Out of scope: Apple Developer ID signing and notarization (no Apple Developer Program account yet), `.dmg` packaging, Intel (`x86_64`) or universal binaries, Homebrew Cask or custom tap distribution, and in-app update checks or auto-updaters (such as Sparkle).

## Users

### Jobs to be done
- Maintainer: cut reproducible, verified releases from git with minimal manual steps, track changes between versions, and recover cleanly when a release fails.
- macOS end user: download, verify, install, and upgrade Wisp without Swift or Command Line Tools, and report the exact running version in bug reports.

### User stories
1. As a maintainer, I want a single version source of truth and an automated release pipeline from git tags, so that every release artifact is reproducible and verified before publication.
2. As a maintainer, I want releases to land as GitHub Release drafts with extracted changelog notes and checksums, so that I can smoke-test the archive before users see it.
3. As a macOS end user, I want to download a prebuilt Apple Silicon archive from GitHub Releases and verify its SHA-256 checksum, so that I can install Wisp without compiling from source.
4. As a macOS end user, I want clear Gatekeeper instructions for ad-hoc signed builds, so that I can launch Wisp on macOS without unexpected security errors.
5. As a macOS end user, I want to see the version and build number in the About Wisp panel, so that I can check my installed version and include it in bug reports.

### Experience
- About Wisp panel: displays `Version <CFBundleShortVersionString> (<CFBundleVersion>)` from `Info.plist` using the standard macOS app menu.
- End-user install and upgrade flow:
  1. Open the latest release page on GitHub Releases and download `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt`.
  2. Verify checksum: `shasum -a 256 -c SHA256SUMS.txt`.
  3. Unzip, drag `Wisp.app` to `/Applications` (replacing any prior copy), and clear the quarantine attribute: `xattr -dr com.apple.quarantine /Applications/Wisp.app`.
- Maintainer release flow:
  1. Update `VERSION` and move entries from `[Unreleased]` to `[X.Y.Z] - YYYY-MM-DD` in `CHANGELOG.md` on `main`.
  2. Tag `vX.Y.Z` on `main` and push the tag.
  3. Wait for the release workflow to publish a draft GitHub Release, download and smoke-test the `.zip`, then click Publish.

## Decisions

### Interfaces

Root `VERSION` file (plain SemVer string):

```text
0.1.0
```

Packaging script environment and artifact interface:

```bash
# Always reads VERSION; optional overrides for build number and signing:
WISP_BUILD_NUMBER="42" \
WISP_SIGN_IDENTITY="-" \
./scripts/package-app.sh release

# Build number derivation when WISP_BUILD_NUMBER is unset:
# git rev-list --count HEAD (fallback: 1)

# Release archive and checksum outputs:
# build/Wisp.app
# build/Wisp-<version>-arm64.zip        (ditto -c -k --sequesterRsrc --keepParent)
# build/SHA256SUMS.txt                  (shasum -a 256 run inside build/, bare filename)
```

Bundle metadata in `Info.plist` (drives the standard macOS About Wisp panel with no custom UI code):

```xml
<key>CFBundleShortVersionString</key>
<string>0.1.0</string>
<key>CFBundleVersion</key>
<string>42</string>
```

Changelog headings (Keep a Changelog format):

```markdown
## [Unreleased]

## [0.1.0] - YYYY-MM-DD
```

Stable download URL used by `wisp.email`, `README.md`, and Getting Started (no hardcoded patch versions on `wisp.email`):

```text
https://github.com/relevatist/wisp/releases/latest
```

### Data model

Not relevant: no SQLite schema or persistent app entities change; version metadata is static build and tag configuration.

### Data flow

1. Maintainer updates `VERSION` and `CHANGELOG.md` on `main`, creates a SemVer tag `vX.Y.Z`, and pushes the tag.
2. A GitHub Actions release workflow triggers on `push` of `v*` tags on `xcode-27` with `fetch-depth: 0` (so `git rev-list --count HEAD` is deterministic).
3. The workflow validates that `VERSION` matches the tag without `v` and that `CHANGELOG.md` contains a `## [<version>]` section.
4. The workflow resolves dependencies with `--only-use-versions-from-resolved-file`, runs the dependency audit, and runs `swift test`.
5. The workflow packages the release bundle, verifies `codesign`, App Sandbox entitlements, and `Info.plist` version strings, and creates `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt`.
6. The workflow creates a draft GitHub Release (marked pre-release automatically when the tag contains `-`, such as `-alpha.1` or `-rc.1`) with the extracted changelog section, Gatekeeper and SHA-256 install snippet, and attached artifacts.
7. Failure handling: any failed validation, test, or verification aborts before creating a release. The maintainer fixes the issue on `main`, deletes and recreates the unpublished tag, and pushes again.
8. Maintainer reviews the draft release, smoke-tests the downloaded archive, and publishes the release.

Rejected: auto-publishing immediately on tag push, because a draft gate prevents broken or unreviewed releases from going live.

### Technology

- Semantic Versioning (`MAJOR.MINOR.PATCH`, `v`-prefixed git tags, `0.x` pre-1.0).
- Ad-hoc code signing (`-`) with existing App Sandbox entitlements; `WISP_SIGN_IDENTITY` remains overridable for future Developer ID signing.
- GitHub Releases distributing Apple Silicon (`arm64`) `.zip` archives created with `ditto` alongside `SHA256SUMS.txt`.
- Keep a Changelog (`CHANGELOG.md`) for curated release notes.

Rejected:
- Apple Developer ID signing and notarization now, because no Apple Developer Program account is available yet.
- `.dmg` packaging via `hdiutil`, because `.zip` via `ditto` is simpler and avoids headless CI flakiness for ad-hoc builds.
- Universal (`arm64` + `x86_64`) binaries, because Intel slices cannot be smoke-tested without Intel hardware and double build size and time.
- Official Homebrew Cask, because it requires notarization; a custom tap is deferred.
- Sparkle or an in-app update checker, because it adds a third-party dependency, conflicts with sandboxed ad-hoc builds, and violates calm software principles.
- Tag-only versioning without a `VERSION` file, because it breaks in shallow clones and source archives.

### Performance

Not relevant: release packaging runs infrequently in CI and adds no runtime hot path.

### Delivery

- Deploy order:
  1. Land versioning, packaging, changelog, release workflow, and maintainer docs on `main`.
  2. Cut and publish `v0.1.0` as a non-prerelease GitHub Release so `/releases/latest` resolves instead of returning 404.
  3. Update `wisp.email`, `README.md`, and Getting Started to link to `/releases/latest` (merging to `main` triggers `deploy-site.yml`).
- Flag: Not relevant: build, release pipeline, and documentation change with no runtime feature toggle.
- Rollback: Before publishing a draft release, delete the draft and delete or move the git tag. After publishing, keep the SemVer tag immutable; annotate the bad release and cut a new patch release (for example, `v0.1.1`). Workflow regressions revert via a normal commit on `main`.
- Environment limits: No Apple Developer Program account yet (ad-hoc signing only). GitHub Actions runs macOS builds on `xcode-27` (`arm64`) and site deploys on `ubuntu-latest`.
- Repo rules: See `AGENTS.md` for delta-plan commit and docs rules. Each `(MR)` step below is delivered as one distinct commit on an agreed branch rather than a separate PR per step: steps 1-3 on `feat/versioning-and-release` merged to `main` before step 4, then step 5 on a branch merged to `main` after step 4.

## Steps

- [ ] 1. Add `VERSION` file, dynamic version and build-number packaging, and release zip and checksum outputs (MR)
  - Done when: `VERSION` (`0.1.0`) drives `CFBundleShortVersionString`, `CFBundleVersion` derives from `git rev-list --count HEAD` (with `WISP_BUILD_NUMBER` override and fallback `1`), and release packaging produces a verified sandboxed `Wisp.app`, `Wisp-<version>-arm64.zip`, and valid `SHA256SUMS.txt` with bare filename (user stories 1, 3, 5).
  - Checks: `./scripts/package-app.sh release`, `codesign --verify --deep --strict build/Wisp.app`, `(cd build && shasum -a 256 -c SHA256SUMS.txt)`, `swift test --only-use-versions-from-resolved-file`
- [ ] 2. Add `CHANGELOG.md`, maintainer release how-to documentation, and `AGENTS.md` release and changelog guidance (MR)
  - Needs: 1
  - Done when: `CHANGELOG.md` exists in Keep a Changelog format with `[Unreleased]` and `[0.1.0]`, a release how-to page exists under `docs/how-to/` and is linked from `README.md`, and `AGENTS.md` documents changelog rules and the ad-hoc signing environment limit (user stories 1, 2).
  - Checks: `cd site && npm run lint && npm run build`
- [ ] 3. Add tag-triggered GitHub Actions release workflow (MR)
  - Needs: 1, 2
  - Done when: Pushing a `v*` tag triggers a workflow on `xcode-27` (`fetch-depth: 0`) that validates tag, `VERSION`, and `CHANGELOG.md`, audits dependencies, runs tests, packages and verifies the sandboxed release bundle and `Info.plist` version, creates `Wisp-<version>-arm64.zip` and `SHA256SUMS.txt`, and creates a draft GitHub Release (marked pre-release if the tag contains `-`) (user stories 1, 2).
  - Checks: `ruby -ryaml -e 'YAML.load_file(".github/workflows/release.yml")'`
- [ ] 4. Cut and publish `v0.1.0` on GitHub Releases (manual)
  - Needs: 1, 2, 3 merged to `main`
  - Done when: `v0.1.0` tag is pushed from `main`, the release workflow creates the draft GitHub Release with `.zip` and `SHA256SUMS.txt`, the downloaded `.zip` passes `shasum -a 256 -c` and launches after `xattr -dr com.apple.quarantine` showing `0.1.0` in About Wisp, and `v0.1.0` is published (non-prerelease) so `/releases/latest` resolves (user stories 2, 3, 4, 5).
- [ ] 5. Update `wisp.email`, `README.md`, and Getting Started with release download links, and delete this plan (MR)
  - Needs: 1, 2, 3, 4
  - Done when: `wisp.email`, `README.md`, and `docs/tutorials/getting-started.md` link to `/releases/latest` with prebuilt `.zip`, SHA-256, and `xattr` install steps (keeping build-from-source as an alternative) and no hardcoded patch version on `wisp.email` (user stories 3, 4); useful decisions moved to code comments or the MR description; deferred work has issues; this file deleted.
  - Checks: `cd site && npm run lint && npm run build`
