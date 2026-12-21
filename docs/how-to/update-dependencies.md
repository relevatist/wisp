---
title: Update dependencies safely
description: Audit SwiftPM dependency updates and verify commit SHAs before building or running Wisp.
order: 1
---

Use this procedure when updating SwiftPM dependencies in Wisp so that malicious or unexpected upstream changes are caught before running `swift test` or launching `Wisp.app`.

## Check for updates

Preview available updates without changing `Package.resolved`:

```sh
swift package update --dry-run
```

For newly published releases, consider waiting a few days before adopting them so upstream compromises are more likely to be noticed and revoked.

## Update and audit before running code

1. Resolve updates without running tests or building the app:

```sh
swift package update
```

2. Run the dependency audit script:

```sh
./scripts/audit-deps.sh
```

The script checks that:
- Every pin in `Package.resolved` uses HTTPS and a 40-character Git commit SHA.
- Every package comes from an expected GitHub owner (`apple`, `swift-server`, `groue`).
- No dependency manifest introduces `.binaryTarget(...)`, `.macro(...)`, or `.plugin(...)` targets.

3. Review the `Package.resolved` diff and inspect upstream commit logs between the old and new revisions (for example, `git -C .build/repositories/<repo> log <old>..<new>`).

4. Build and test using only the pinned revisions, keeping SwiftPM's default manifest sandbox enabled (do not pass `--disable-sandbox`):

```sh
swift test --only-use-versions-from-resolved-file
./scripts/package-app.sh
```

`scripts/package-app.sh` passes `--only-use-versions-from-resolved-file` automatically so packaging always uses the exact commit SHAs committed in `Package.resolved`.
