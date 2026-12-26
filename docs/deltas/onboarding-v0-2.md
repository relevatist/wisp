---
status: active
---
# Account onboarding v0.2

## Goal
Make adding an IMAP/SMTP account in Wisp fast and reliable through built-in provider presets, privacy-preserving automatic server discovery for custom domains, and inline app-password guidance.

Out of scope: OAuth2 (XOAUTH2), third-party central ISPDB queries (for example, Mozilla ISPDB), Microsoft Autodiscover, and auto-detection while editing existing saved accounts.

## Users

### Jobs to be done
- New Wisp user (major provider): add Gmail, iCloud Mail, Fastmail, Yahoo Mail, or Proton Mail Bridge without looking up IMAP/SMTP hosts, ports, security modes, or `appendToSent`, and know where to create an app password.
- New Wisp user (custom domain): add a custom-domain account hosted on a standard provider (Google Workspace, iCloud+, Fastmail) or a self-hosted mail server (Mozilla autoconfig XML or RFC 6186 SRV) without manual server entry.
- Existing Wisp user (editing an account): adjust credentials or account settings without background discovery overwriting saved server details.

### User stories
1. As a new user with a Gmail, iCloud, Fastmail, or Yahoo address, I want Wisp to auto-fill server settings and show app-password guidance as soon as I enter my email, so that I can connect without searching provider docs.
2. As a Proton Mail Bridge user, I want to pick Proton Mail Bridge from a provider menu, so that Wisp fills the local Bridge ports and STARTTLS settings automatically.
3. As a custom-domain user, I want Wisp to discover my IMAP and SMTP servers from my own domain (autoconfig XML, DNS SRV, or MX provider match) without leaking my domain to third-party databases, so that setup is automatic and private.
4. As a user whose domain cannot be auto-detected or whose connection test fails, I want Wisp to quietly expand Server Settings, so that I can enter or adjust IMAP/SMTP values manually.
5. As an existing user editing a saved account, I want Wisp to leave my server settings untouched, so that editing my password or display name never breaks a working setup.

### Experience
- New Account sheet adds a Provider menu: `Auto-detect` (default), `Gmail`, `iCloud Mail`, `Fastmail`, `Yahoo Mail`, `Proton Mail Bridge`, and `Custom`.
- Typing an email whose domain contains a `.` in `Auto-detect` mode triggers discovery. Built-in presets apply immediately; custom domains debounce 500ms and show a quiet inline status ("Looking up mail servers for <domain>...").
- Successful discovery shows a subtle source caption (for example, "Configured for Gmail" or "Discovered via DNS SRV for example.com") and keeps `Server Settings` (IMAP, SMTP, Sent Mail) collapsed by default.
- Matched or selected presets that require an app password or Bridge password show a compact 1-2 line callout under Password with a clickable external link to the provider's official help page.
- Discovery misses are quiet and non-blocking: show a secondary caption and auto-expand `Server Settings`. Selecting `Custom`, failing a connection test, or editing an existing account also expands `Server Settings`.

## Decisions

### Interfaces

`WispCore` exposes provider presets, discovery result types, injectable network/DNS boundaries for offline tests, a discovery service, and a pure onboarding form-state helper for unit-testing disclosure and manual-edit guards. It reuses existing `ConnectionSecurity` (`.tls`, `.starttls`) and `Account` types.

```swift
public struct MailProviderPreset: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let domains: [String]
    public let mxSuffixes: [String]
    public let imapHost: String
    public let imapPort: Int
    public let imapSecurity: ConnectionSecurity
    public let smtpHost: String
    public let smtpPort: Int
    public let smtpSecurity: ConnectionSecurity
    public let appendToSent: Bool
    public let passwordGuidance: String?
    public let helpURL: URL?

    public static let all: [MailProviderPreset]
    public static func match(domain: String) -> MailProviderPreset?
    public static func match(mxHost: String) -> MailProviderPreset?
}

public enum DiscoverySource: Sendable, Equatable, Hashable {
    case preset(providerName: String)
    case domainAutoconfig(domain: String)
    case dnsSRV(domain: String)
    case dnsMXPreset(providerName: String, domain: String)
}

public struct DiscoveredMailConfig: Sendable, Equatable {
    public let imapHost: String
    public let imapPort: Int
    public let imapSecurity: ConnectionSecurity
    public let smtpHost: String
    public let smtpPort: Int
    public let smtpSecurity: ConnectionSecurity
    public let username: String
    public let appendToSent: Bool
    public let preset: MailProviderPreset?
    public let source: DiscoverySource
}

public protocol AutoconfigHTTPFetching: Sendable {
    func fetch(url: URL, timeout: TimeInterval) async throws -> Data
}

public struct SRVRecord: Sendable, Equatable {
    public let priority: UInt16
    public let weight: UInt16
    public let port: UInt16
    public let target: String
}

public struct MXRecord: Sendable, Equatable {
    public let preference: UInt16
    public let exchange: String
}

public protocol DNSRecordQuerying: Sendable {
    func querySRV(name: String, timeout: TimeInterval) async throws -> [SRVRecord]
    func queryMX(domain: String, timeout: TimeInterval) async throws -> [MXRecord]
}

public struct MailAutoconfigService: Sendable {
    public init(
        httpFetcher: any AutoconfigHTTPFetching = URLSessionAutoconfigFetcher(),
        dnsQuerier: any DNSRecordQuerying = DNSSDRecordQuerier()
    )

    /// Returns nil on miss, network/parse error, validation rejection, or cancellation.
    /// Never throws blocking errors to the UI.
    public func discover(email: String) async -> DiscoveredMailConfig?
}
```

Defaults and error handling:
- `AutoconfigHTTPFetching` and `DNSRecordQuerying` may throw on network, DNS, or timeout failures (4s timeout for both HTTPS and DNS queries).
- `MailAutoconfigService.discover(email:)` catches errors and validation rejections per layer, logs a sanitized failure category, and advances to the next layer, returning `nil` if all layers miss or the task is cancelled.
- Non-preset defaults: `username` defaults to the normalized full email address for presets, SRV, and MX matches (and uses XML `%EMAILADDRESS%` / `%EMAILLOCALPART%` expansion when provided); `appendToSent` defaults to `true` for XML and SRV results and uses the preset value for preset and MX matches.
- `AccountOnboardingState` (pure struct in `WispCore`) governs `Server Settings` disclosure expansion, `serverSettingsEditedManually`, and programmatic config application so Stories 4 and 5 are unit-tested without UI tests.

Built-in provider presets:

| Provider | Match domains | MX suffixes | IMAP | SMTP | `appendToSent` | Password help |
| --- | --- | --- | --- | --- | --- | --- |
| Gmail | `gmail.com`, `googlemail.com` | `.google.com`, `.googlemail.com` | `imap.gmail.com:993` (`.tls`) | `smtp.gmail.com:465` (`.tls`) | `false` | App password + link |
| iCloud Mail | `icloud.com`, `me.com`, `mac.com` | `.mail.icloud.com` | `imap.mail.me.com:993` (`.tls`) | `smtp.mail.me.com:587` (`.starttls`) | `true` | App-specific password + link |
| Fastmail | `fastmail.com`, `fastmail.fm` | `.messagingengine.com` | `imap.fastmail.com:993` (`.tls`) | `smtp.fastmail.com:465` (`.tls`) | `false` | App password + link |
| Yahoo Mail | `yahoo.com`, `ymail.com`, `rocketmail.com` | - | `imap.mail.yahoo.com:993` (`.tls`) | `smtp.mail.yahoo.com:465` (`.tls`) | `false` | App password + link |
| Proton Mail Bridge | `proton.me`, `protonmail.com`, `protonmail.ch`, `pm.me` | `.protonmail.ch` | `127.0.0.1:1143` (`.starttls`) | `127.0.0.1:1025` (`.starttls`) | `false` | Bridge password + link |

### Data model
Not relevant: no persistent SQLite schema or `Account` model changes; transient discovery types are covered under Interfaces.

### Data flow

```mermaid
flowchart TD
    Email["Email edited in Auto-detect mode"] --> Guard{"Edit mode or serverSettingsEditedManually?"}
    Guard -- Yes --> Stop["Do not overwrite server fields"]
    Guard -- No --> Cancel["Cancel prior in-flight discovery task"]
    Cancel --> ValidDomain{"Domain after @ contains '.'?"}
    ValidDomain -- No --> Idle["Wait for complete domain"]
    ValidDomain -- Yes --> Preset{"1. Built-in domain preset match?"}
    Preset -- Yes --> Apply["Apply config and show source caption"]
    Preset -- No --> Debounce["Wait 500ms"]
    Debounce --> XML["2. HTTPS autoconfig XML (4s timeout)"]
    XML -- Valid IMAP+SMTP --> ValidateXML{"Validate XML hosts/ports/TLS"}
    ValidateXML -- Pass --> Apply
    ValidateXML -- Reject --> SRV["3. RFC 6186 DNS SRV (4s timeout)"]
    XML -- Miss/Error --> SRV
    SRV -- Valid IMAP+SMTP --> ValidateSRV{"Validate SRV hosts/ports/TLS"}
    ValidateSRV -- Pass --> Apply
    ValidateSRV -- Reject --> MX["4. DNS MX lookup (4s timeout) -> known provider suffix"]
    SRV -- Miss/Error --> MX
    MX -- Match --> Apply
    MX -- Miss/Error --> Fallback["5. Quiet miss caption; expand Server Settings"]
```

- Autoconfig XML probes `https://autoconfig.<domain>/mail/config-v1.1.xml` first, then `https://<domain>/.well-known/autoconfig/mail/config-v1.1.xml`, with a 4s timeout. It prefers `SSL` (`.tls`) over `STARTTLS` (`.starttls`), rejects `plain`, and expands `%EMAILADDRESS%` and `%EMAILLOCALPART%` username placeholders.
- DNS SRV queries `_imaps._tcp.<domain>`, `_submissions._tcp.<domain>`, and `_submission._tcp.<domain>` (4s timeout), chooses lowest priority then highest weight, and ignores `.` targets.
- Cancellation: any in-flight discovery task is cancelled immediately before every new email evaluation (including instant preset matches), when the provider menu selection changes, or when the sheet closes.
- Sheet state hooks: applying a discovered or preset config programmatically must respect `usernameEditedManually` and must not trip `serverSettingsEditedManually` or the existing `onChange(of: imapSecurity/smtpSecurity)` port rewriter (so non-default ports such as Proton Mail Bridge `1143`/`1025` are preserved). Explicitly picking a provider from the menu applies that preset and clears `serverSettingsEditedManually`.

### Technology
- Use built-in Apple frameworks only: `URLSession`, `XMLParser`, and macOS `dnssd` (`DNSServiceQueryRecord`) for SRV and MX lookups. Zero new SwiftPM dependencies.
- Rejected: Mozilla central ISPDB (`ispdb.mozillamessaging.com`), because querying a third-party database leaks the user's domain.
- Rejected: third-party DNS SwiftPM packages, because macOS `dnssd` is built-in, sandbox-compatible, and avoids adding dependency audit surface.

### Security and privacy
- HTTPS only for autoconfig XML; no HTTP downgrade; standard `URLSession` TLS certificate validation.
- Reject `plain` socket types from XML or DNS; allow only `.tls` and `.starttls`.
- Validate all remotely discovered hosts and ports: reject empty, whitespace, or malformed hostnames, `.` targets, ports outside `1...65535`, and loopback or link-local hosts (`127.0.0.0/8`, `localhost`, `::1`, `169.254.0.0/16`). Loopback (`127.0.0.1`) is used only via the hardcoded `Proton Mail Bridge` preset (selected from the menu, or matched by Proton domains or `.protonmail.ch` MX records); untrusted remote XML and SRV loopback targets remain rejected.
- Zero third-party leaks: network and DNS queries contact only the user's own email domain.
- Runs under the existing App Sandbox entitlement `com.apple.security.network.client`.

### Observability
- Add an `.autoconfig` case to `WispLogCategory` and log discovery source and sanitized failure category through `WispLog`. Never log passwords or full email addresses.
- Signals that each step works: offline unit tests pass; sandboxed `Wisp.app` displays the expected discovery source caption and completes a connection test without sandbox or error entries in `wisp.log`.

### Performance
Not relevant: single-user interactive form lookup with short budgets; the 500ms debounce and 4s timeouts are covered under Data flow.

### Delivery
- Deploy order: Not relevant: single desktop app binary with no backend service or schema migration.
- Flag: Not relevant: additive UI and core behavior in a pre-1.0 desktop app; users can always pick `Custom` or expand `Server Settings`.
- Rollback: revert the merge commit on `main` (or keep the prior release artifact) if account setup or connection tests regress in manual QA or `wisp.log`.
- Repo rules: see `AGENTS.md` (delta-plan commits, SwiftPM toolchain, App Sandbox packaging, site checks, prose rules). Agreed branch for this plan: `feat/onboarding`.
- Environment limits: see `AGENTS.md` (no additional limits).

## Verification
- Automated checks (primary gate):
  - `swift test --only-use-versions-from-resolved-file`: offline TDD unit tests covering:
    - `MailProviderPreset`: domain and MX suffix matching, `appendToSent` defaults (stories 1, 2).
    - `AutoconfigXMLParser`: valid and malformed XML fixtures, `SSL` over `STARTTLS` preference, `plain` rejection, and `%EMAILADDRESS%` / `%EMAILLOCALPART%` expansion (story 3).
    - `DNSRecordParser`: SRV and MX wire RDATA parsing, priority/weight selection, and `.` target filtering (story 3).
    - `MailAutoconfigService`: layer precedence, validation-rejection fallthrough to next layer, host/port/loopback rejection, and task cancellation (stories 1-3).
    - `AccountOnboardingState`: `Server Settings` disclosure collapse/expand rules (auto-detect success, miss, `Custom`, connection-test failure, edit mode) and `serverSettingsEditedManually` / `usernameEditedManually` / non-default port preservation (stories 2, 4, 5).
  - `swift build --only-use-versions-from-resolved-file` and `./scripts/package-app.sh` to verify compilation and sandboxed app bundle packaging.
  - `cd site && npm run lint && npm run build` to verify documentation frontmatter, links, and site build.
- Manual QA (cannot be automated in SwiftPM because Xcode UI testing is unavailable in this toolchain and live external DNS/HTTPS lookups would be flaky in CI):
  - Verify New Account sheet visual layout and external app-password link opening in sandboxed `build/Wisp.app`.
  - Run one live DNS SRV/MX and HTTPS autoconfig lookup in sandboxed `build/Wisp.app` to confirm `dnssd` and `URLSession` work under macOS App Sandbox.

## Documentation
- User-facing docs (repo, shipped in Step 4):
  - `README.md`: update account setup summary and supported provider presets.
  - `ROADMAP.md`: mark v0.2.0 onboarding items shipped / update milestone status per `AGENTS.md`.
  - `docs/tutorials/getting-started.md`: update "Add your first account" to cover provider presets, automatic discovery, app-password guidance, and manual fallback.
  - `CHANGELOG.md`: add onboarding v0.2.0 changes under `## [Unreleased]`.
- Technical docs: no `AGENTS.md` or reference-doc architecture changes required beyond moving key decisions to code comments or the final MR description in Step 4.

## Steps
- [x] 1. Core onboarding discovery, form-state helper, and offline TDD tests (MR)
  - Done when: `.autoconfig` log category, `MailProviderPreset`, Mozilla autoconfig XML parser, `dnssd` SRV/MX lookup and wire RDATA parser, `MailAutoconfigService`, and `AccountOnboardingState` are implemented in `WispCore` with offline unit tests proving stories 1-5, layer fallthrough, host/port/loopback validation, and cancellation.
  - Checks: `swift test --only-use-versions-from-resolved-file && swift build --only-use-versions-from-resolved-file`
- [x] 2. Add Account UX with presets, auto-detection, and inline app-password guidance (MR)
  - Needs: 1
  - Done when: New Account sheet wires `AccountOnboardingState` and `MailAutoconfigService` for provider menu selection, 500ms debounced auto-detect, manual-edit and port-preservation guards, inline app-password guidance with clickable help links, and collapsible `Server Settings` (stories 1-5).
  - Checks: `swift test --only-use-versions-from-resolved-file && swift build --only-use-versions-from-resolved-file && ./scripts/package-app.sh`
- [ ] 3. Sandboxed manual QA in `build/Wisp.app` (manual)
  - Needs: 2
  - Done when: sandboxed `build/Wisp.app` is verified for sheet layout, app-password link opening, and at least one live DNS/HTTPS discovery lookup with no sandbox or error entries in `wisp.log`.
- [ ] 4. Documentation updates and plan cleanup (MR)
  - Needs: 1, 2, 3
  - Done when: `README.md`, `ROADMAP.md`, `docs/tutorials/getting-started.md`, and `CHANGELOG.md` (`## [Unreleased]`) reflect v0.2.0 onboarding; useful decisions and references moved to code comments or the MR description; deferred work has issues; this file deleted.
  - Checks: `swift test --only-use-versions-from-resolved-file && cd site && npm run lint && npm run build`

## References
- `ROADMAP.md`: tracks v0.2.0 scope and deferred post-v0.2 work (OAuth2, Compose, Native Reading).
- `AGENTS.md`: repository build, App Sandbox, documentation, and delta-plan commit conventions.
