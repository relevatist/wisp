---
status: active
---
# Website

## Goal

Ship a lightweight, static marketing and documentation website for Wisp at `https://wisp.email`, built from `site/` and `docs/` in this repository and automatically deployed to Cloudflare Workers with Static Assets via GitHub Actions.

Outside reference: `~/Downloads/wisp-handoff/HANDOFF.md` holds design tokens, SVG marks, and accessibility/responsive rules. This plan wins on conflict, including copy, shortcuts, and hero visual adapted to Wisp v0.1.

Out of scope: macOS app icon, menu bar icon, and AccentColor changes in `Sources/Wisp/`; PR preview deployments; changelog, commercial download, and billing pages.

## Users

### Jobs to be done
- Prospective macOS user: understand what Wisp is (calm, private by default, keyboard-first, native macOS 15+, open-source Apache 2.0) and how to get or build it.
- Existing Wisp user: read and search documentation for installation, account setup, keyboard shortcuts, custom keybindings, privacy, and troubleshooting.
- Maintainer or contributor: edit Markdown docs or site pages, verify them locally and in CI, and have `wisp.email` update automatically on merge to `main`.

### User stories
1. As a prospective macOS user, I want a clear overview of Wisp's principles, v0.1 shortcuts, and real app UI, so that I can decide whether to install or build it.
2. As an existing Wisp user, I want browsable and searchable documentation with working links, so that I can configure accounts, learn shortcuts, and troubleshoot issues.
3. As a maintainer or contributor, I want docs written in Markdown to render on both GitHub and the website and deploy automatically on merge to `main`, so that docs stay current without manual publishing.

### Experience
- Theme follows OS `prefers-color-scheme` (light and dark); no manual theme toggle.
- Responsive layout switches at `<= 720px` with accessible disclosure menus (`aria-expanded`).
- Minimum 4.5:1 text contrast (`--accent-text` `#4A58C0` on light; never `#6C7CE0` for small text on light), 3px Periwinkle focus outlines, and `>= 44px` interactive targets.
- Quiet, plain voice: no exclamation marks, no emoji.
- Zero third-party trackers, analytics, or external font requests.

## Decisions

### Interfaces

Site routes (`docs/deltas/` excluded):

```text
/                         Home (marketing overview, shortcuts, install CTA)
/docs/                    Docs index with Pagefind search
/docs/<section>/<slug>/   Diataxis page (tutorials | how-to | reference | explanation)
```

Docs Markdown frontmatter schema:

```ts
const docsFrontmatter = z.object({
  title: z.string(),
  description: z.string(),
  order: z.number().optional(),
});
```

Debug-only demo launch interface for screenshot capture:

```swift
#if DEBUG
let isDemoMode = CommandLine.arguments.contains("--demo")
// When true: open a seeded fake-mail SQLite fixture with sync disabled
// and no Keychain or real database access.
#endif
```

Hero screenshot `<picture>` contract:

```html
<picture>
  <source srcset="/images/hero-dark.webp" type="image/webp" media="(prefers-color-scheme: dark)">
  <img src="/images/hero-light.webp" alt="Wisp mail client on macOS" width="1200" height="750">
</picture>
```

Content adaptation:
- Primary CTA links to the install doc and GitHub (`https://github.com/relevatist/wisp`) instead of a commercial download.
- Meta line: `Open source (Apache 2.0) - Requires macOS 15 or later - v0.1 alpha`.
- Pillars reflect real Wisp behavior (Calm, Private by default, Keyboard-first) and v0.1 shortcuts from `README.md` (`j`/`k`, `e`, `r`, `c`, `/`, `#`, `u`, `Cmd+K`).
- Top nav: `Features`, `Shortcuts`, `Docs`, `GitHub`. Footer: `Copyright 2026 Relevatist Inc. - wisp.email` with real links only.
- Initial docs: frontmatter added to `docs/how-to/update-dependencies.md`, plus `docs/tutorials/getting-started.md`, `docs/reference/keyboard-shortcuts.md`, and `docs/reference/data-and-privacy.md`.

Rejected: HTML/CSS app-window illustration from `HANDOFF.md`, because it does not match Wisp's actual SwiftUI layout (`NavigationSplitView` plus peripheral status bar).

Rejected: Handoff's fictional docs sections (Snooze, Notifications) and commercial placeholders (`[PRICE]`), because they do not match Wisp v0.1 or the repo's Diataxis rule.

### Data model

Not relevant: static site with no database, user accounts, or runtime state (docs frontmatter schema is in Interfaces).

### Data flow

- Build time: Astro reads `../docs/{tutorials,how-to,reference,explanation}/*.md`, rewrites relative `.md` links to `/docs/<section>/<slug>/`, and builds static HTML, CSS, and assets into `site/dist`. Pagefind then indexes `site/dist`.
- CI on PRs and pushes to `main`: a separate `ubuntu-latest` `site` job in `.github/workflows/ci.yml` runs `npm ci`, `npm run lint`, and `npm run build` so the macOS `xcode-27` runner stays dedicated to Swift. Existing `dependency-review.yml` covers `site/package-lock.json`.
- Deploy on push to `main`: `.github/workflows/deploy-site.yml` triggers on `site/**`, `docs/**` (excluding `docs/deltas/**`), `.github/workflows/deploy-site.yml`, and `workflow_dispatch`; it runs lint and build, then deploys `site/dist` via SHA-pinned `cloudflare/wrangler-action` (`command: deploy`).
- Runtime: Cloudflare edge serves static assets. Pagefind search runs 100% client-side on `/docs/` only. No backend API or external network calls occur.

Rejected: PR preview deployments for v1, because local dev and `wrangler` preview are sufficient and keep CI and secrets simpler.

### Technology

- Mirror `wicket/site`: Astro (`output: "static"`), `@astrojs/markdown-satteri` for relative `.md` link rewriting, Pagefind (`astro build && pagefind --site dist`), `@fontsource/manrope` (self-hosted WOFF2 400/500/600 with bundled SIL OFL license), Biome plus `astro check`, and `site/.nvmrc` for Node version pinning.
- Hosting target: Cloudflare Workers with Static Assets via `site/wrangler.json` (`name: "wisp-email"`, `assets: { directory: "./dist" }`).

Rejected: Cloudflare Pages, because Cloudflare guides new static sites to Workers with Static Assets and `wicket` already uses that setup.

Rejected: Client-side JS framework (React, Vue, or similar), because the site is static content and should stay fast and quiet.

### Performance

- Zero client-side JS framework; small vanilla JS only for mobile disclosure menus and Pagefind search on `/docs/`.
- Self-hosted Manrope 400/500/600 Latin WOFF2 (`font-display: swap`); zero third-party fonts, trackers, or analytics.
- Optimized WebP hero screenshots with explicit `width` and `height` inside `<picture>` with `media="(prefers-color-scheme: dark)"` so browsers fetch only the active theme image and avoid layout shift.

### Delivery

- Deploy order: develop steps 1-5 as sequential commits on `feat/site` (ticked on `feat/site` as each commit lands, per `AGENTS.md`) -> add `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` to GitHub repository secrets -> merge `feat/site` to `main` in step 6 (triggers `deploy-site.yml` to create and deploy the `wisp-email` Worker) -> bind custom domain `wisp.email` to `wisp-email` in Cloudflare -> verify live site -> final commit links `wisp.email` and deletes this plan. No other services depend on it.
- Flag: Not relevant: standalone public static site.
- Rollback: revert the commit on `main` (auto-redeploys via `deploy-site.yml`) or roll back to a previous Worker version via the Cloudflare dashboard or `wrangler rollback`.
- Repo rules: `AGENTS.md` (`Documentation`, `Git and Prose Conventions`, `Toolchain and Build Constraints`).

## Steps

- [x] 1. Add debug-only demo fixture mode to Wisp for screenshot capture (MR)
  - Done when: Launching a debug build with `--demo` opens the 3-pane UI with seeded fake mail, disables sync (zero network calls), and does not touch the user's real SQLite database or Keychain.
  - Checks: `swift build --only-use-versions-from-resolved-file && swift build -c release --only-use-versions-from-resolved-file && swift test --only-use-versions-from-resolved-file`

- [x] 2. Capture light and dark screenshots of Wisp in demo mode (manual)
  - Needs: 1
  - Done when: Light and dark screenshots of the demo window are captured locally and ready for WebP optimization in step 3.

- [x] 3. Scaffold the static site, build Home with light/dark hero screenshots, and add the site CI job (MR)
  - Needs: 2
  - Done when: `tokens.css` and SVG marks/favicon are imported from `wisp-handoff/` into `site/`; Home (`/`) renders in light and dark modes with real v0.1 copy, shortcuts, optimized light/dark WebP `<picture>` screenshots, and mobile disclosure menu (user story 1); passes 4.5:1 contrast and `<= 720px` responsive checks; `.github/workflows/ci.yml` runs the `ubuntu-latest` `site` lint and build job; `AGENTS.md` lists site build and lint commands.
  - Checks: `cd site && npm ci && npm run lint && npm run build`

- [ ] 4. Add Docs layout, Diataxis collection, Pagefind search, and initial user docs (MR)
  - Needs: 3
  - Done when: All Diataxis docs build to `/docs/<section>/<slug>/` with `docs/deltas/` excluded; relative `.md` links work on both GitHub and the site; Pagefind search returns results on `/docs/`; mobile docs menu and sticky TOC work; frontmatter is added to `docs/how-to/update-dependencies.md`; initial user docs (`getting-started.md`, `keyboard-shortcuts.md`, `data-and-privacy.md`) are published and linked from `README.md` (user stories 2 and 3).
  - Checks: `cd site && npm run lint && npm run build`

- [ ] 5. Add Cloudflare Workers Static Assets config and deploy workflow (MR)
  - Needs: 4
  - Done when: `site/wrangler.json` (`wisp-email` Worker serving `./dist`) and `.github/workflows/deploy-site.yml` (SHA-pinned `cloudflare/wrangler-action`) are in place and local lint and build pass.
  - Checks: `cd site && npm run lint && npm run build`

- [ ] 6. Configure Cloudflare secrets, merge to `main`, and bind `wisp.email` (manual)
  - Needs: 5
  - Done when: `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` are set in GitHub secrets, merging `feat/site` to `main` triggers `deploy-site.yml` to deploy `wisp-email` cleanly, and `https://wisp.email` serves Home and `/docs/` over HTTPS in light and dark modes with working Pagefind search.

- [ ] 7. Link `https://wisp.email` in docs and delete this plan (MR)
  - Needs: 1, 2, 3, 4, 5, 6
  - Done when: `README.md` links to `https://wisp.email`; useful decisions moved to code comments or the MR description; deferred work has issues; this file deleted.
  - Checks: `cd site && npm run lint && npm run build`
