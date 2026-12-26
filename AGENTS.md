# AGENTS.md

Repository rules and workflows for Wisp.

## Toolchain and Build Constraints

- Target platform: macOS 15+.
- `xcodebuild` is not active in this environment. Do not add `.xcodeproj` or `.xcworkspace` files.
- Use Swift Package Manager (`Package.swift`) with macOS Command Line Tools for all builds and tests.
- Standard commands:
  - Build: `swift build`
  - Test: `swift test`
  - Package app bundle: `./scripts/package-app.sh` (pass `release` for a release build; outputs `build/Wisp.app` with App Sandbox entitlements from `scripts/Wisp.entitlements`, ad-hoc signed unless `WISP_SIGN_IDENTITY` is set)
  - Site dev server: `cd site && npm run dev`
  - Site lint: `cd site && npm run lint`
  - Site build: `cd site && npm run build`
- Code signing limit: No Apple Developer Program account is available yet. CI and local packaging use ad-hoc signing (`-`) by default; keep `WISP_SIGN_IDENTITY` overridable for future Developer ID signing.

## Architecture and Code Layout

- `Sources/WispCore/`: Core library (mail protocols, storage, sync, keymap, models). Keep all IMAP/SMTP I/O, MIME parsing, and SQLite writes off `@MainActor`.
- `Sources/Wisp/`: SwiftUI macOS application target with targeted AppKit bridges where needed.
- `Tests/WispTests/`: Unit and protocol tests targeting `WispCore`.
- `site/`: Astro static site for `wisp.email`, deployed to Cloudflare Workers with Static Assets from `main` via `.github/workflows/deploy-site.yml`. Reads `docs/{tutorials,how-to,reference,explanation}/*.md` directly (excluding `docs/deltas/`). Use `swift run Wisp --demo` (debug-only, in-memory fixture) when updating `site/public/images/hero-{light,dark}.webp`.
- Store account passwords in macOS Keychain (`Security.framework`), never in SQLite or config files.

## Core Principles

- Calm software:
  - No Dock badge counts.
  - No OS notification popups or notification sounds.
  - No numeric unread counters in the sidebar (subtle unread dot only).
  - No modal error popups interrupting reading (use quiet peripheral status or inline errors).
- Privacy by default:
  - Block all remote images, stylesheets, fonts, media, tracking pixels, and external resources when opening messages.
  - Require an explicit per-message user action to load remote content.
  - Disable JavaScript in HTML message views.
- Keyboard-first:
  - Expose major navigation and triage actions through single-key/chord defaults, a `Cmd+K` command palette, and a `?` cheatsheet.
  - Keep `CommandRegistry` as the single source of truth for command metadata and bindings, with sparse user overrides in `Application Support/Wisp/keybindings.json` (`~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json` when sandboxed).

## Documentation

- `README.md` is the entry point: overview, build, first use, shortcuts, data locations, troubleshooting. Keep it current when behavior changes.
- `ROADMAP.md` tracks planned post-v0.1 milestones, scope, and non-goals. Keep it current when milestones ship or priorities change.
- Put documentation that does not fit in the README under `docs/`, organized by the Diataxis framework (https://diataxis.fr/):
  - `docs/tutorials/`: learning-oriented lessons for new users.
  - `docs/how-to/`: task-oriented guides for specific goals.
  - `docs/reference/`: precise technical descriptions (commands, config, storage).
  - `docs/explanation/`: background, design decisions, and rationale.
- Keep each page to one Diataxis type. Link between types; do not mix them.
- Every file under `docs/{tutorials,how-to,reference,explanation}/*.md` is published on `wisp.email/docs/` and must have YAML frontmatter with `title` and `description` (and optional `order`).
- Do not include a leading `# H1` in the markdown body; the Docs layout renders `title` as the page `<h1>`.
- Use relative `.md` links between docs pages (they work on GitHub and the site build rewrites them to `/docs/<section>/<slug>/`).
- Link new `docs/` pages from the README.
- Run `cd site && npm run lint && npm run build` after editing `docs/` or `site/`.

## Git and Prose Conventions

- Develop v0.1 steps sequentially on `feat/mvp` (one commit per completed step) before merging to `main`.
- For delta plans, do not create separate merge or pull requests for each step; create distinct commits on a branch the user agrees on, then merge to `main` once ready.
- Use scoped commit messages (for example, `scaffold: add SwiftPM package and app bundler`).
- Keep `CHANGELOG.md` in Keep a Changelog format: add user-visible changes under `## [Unreleased]`, and update both `VERSION` (SemVer, no leading `v`) and `CHANGELOG.md` before tagging `v<version>`.
- Keep documentation, comments, and commit messages concise and ASCII-only.
- Do not use em dashes; use plain `-` dashes instead.
