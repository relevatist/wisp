import Foundation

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
    public let passwordPlaceholder: String
    public let passwordGuidance: String?
    public let helpURL: URL?

    public init(
        id: String,
        displayName: String,
        domains: [String],
        mxSuffixes: [String],
        imapHost: String,
        imapPort: Int,
        imapSecurity: ConnectionSecurity,
        smtpHost: String,
        smtpPort: Int,
        smtpSecurity: ConnectionSecurity,
        appendToSent: Bool,
        passwordPlaceholder: String = "App password",
        passwordGuidance: String?,
        helpURL: URL?
    ) {
        self.id = id
        self.displayName = displayName
        self.domains = domains
        self.mxSuffixes = mxSuffixes
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapSecurity = imapSecurity
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpSecurity = smtpSecurity
        self.appendToSent = appendToSent
        self.passwordPlaceholder = passwordPlaceholder
        self.passwordGuidance = passwordGuidance
        self.helpURL = helpURL
    }

    public static let gmail = MailProviderPreset(
        id: "gmail",
        displayName: "Gmail",
        domains: ["gmail.com", "googlemail.com"],
        mxSuffixes: [".google.com", ".googlemail.com"],
        imapHost: "imap.gmail.com",
        imapPort: 993,
        imapSecurity: .tls,
        smtpHost: "smtp.gmail.com",
        smtpPort: 465,
        smtpSecurity: .tls,
        appendToSent: false,
        passwordGuidance: "Use a Google App Password (requires 2-Step Verification).",
        helpURL: URL(string: "https://support.google.com/accounts/answer/185833")
    )

    public static let iCloud = MailProviderPreset(
        id: "icloud",
        displayName: "iCloud Mail",
        domains: ["icloud.com", "me.com", "mac.com"],
        mxSuffixes: [".mail.icloud.com"],
        imapHost: "imap.mail.me.com",
        imapPort: 993,
        imapSecurity: .tls,
        smtpHost: "smtp.mail.me.com",
        smtpPort: 587,
        smtpSecurity: .starttls,
        appendToSent: true,
        passwordGuidance: "Use an app-specific password from your Apple Account.",
        helpURL: URL(string: "https://support.apple.com/en-us/102654")
    )

    public static let fastmail = MailProviderPreset(
        id: "fastmail",
        displayName: "Fastmail",
        domains: ["fastmail.com", "fastmail.fm"],
        mxSuffixes: [".messagingengine.com"],
        imapHost: "imap.fastmail.com",
        imapPort: 993,
        imapSecurity: .tls,
        smtpHost: "smtp.fastmail.com",
        smtpPort: 465,
        smtpSecurity: .tls,
        appendToSent: false,
        passwordGuidance: "Use a Fastmail app password with IMAP and SMTP access.",
        helpURL: URL(string: "https://www.fastmail.help/hc/en-us/articles/360058752854-App-passwords")
    )

    public static let yahoo = MailProviderPreset(
        id: "yahoo",
        displayName: "Yahoo Mail",
        domains: ["yahoo.com", "ymail.com", "rocketmail.com"],
        mxSuffixes: [],
        imapHost: "imap.mail.yahoo.com",
        imapPort: 993,
        imapSecurity: .tls,
        smtpHost: "smtp.mail.yahoo.com",
        smtpPort: 465,
        smtpSecurity: .tls,
        appendToSent: false,
        passwordGuidance: "Use a Yahoo app password from Account Security.",
        helpURL: URL(string: "https://help.yahoo.com/kb/SLN15241.html")
    )

    // Hardcoded local Bridge exception: remote XML/SRV/MX discovery rejects loopback hosts.
    public static let protonMailBridge = MailProviderPreset(
        id: "proton-bridge",
        displayName: "Proton Mail Bridge",
        domains: ["proton.me", "protonmail.com", "protonmail.ch", "pm.me"],
        mxSuffixes: [".protonmail.ch"],
        imapHost: "127.0.0.1",
        imapPort: 1143,
        imapSecurity: .starttls,
        smtpHost: "127.0.0.1",
        smtpPort: 1025,
        smtpSecurity: .starttls,
        appendToSent: false,
        passwordPlaceholder: "Bridge password",
        passwordGuidance: "Use the Bridge password shown in the Proton Mail Bridge app.",
        helpURL: URL(string: "https://proton.me/support/imap-smtp-and-pop3-setup")
    )

    public static let all: [MailProviderPreset] = [
        gmail,
        iCloud,
        fastmail,
        yahoo,
        protonMailBridge,
    ]

    public static func preset(id: String) -> MailProviderPreset? {
        all.first { $0.id == id }
    }

    public static func match(domain: String) -> MailProviderPreset? {
        let normalized = normalizeHost(domain)
        guard !normalized.isEmpty else { return nil }
        return all.first { $0.domains.contains(normalized) }
    }

    public static func match(mxHost: String) -> MailProviderPreset? {
        let normalized = normalizeHost(mxHost)
        guard !normalized.isEmpty else { return nil }
        return all.first { preset in
            preset.mxSuffixes.contains { suffix in
                normalized.hasSuffix(suffix)
            }
        }
    }

    public func discoveredConfig(email: String, source: DiscoverySource? = nil) -> DiscoveredMailConfig {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return DiscoveredMailConfig(
            imapHost: imapHost,
            imapPort: imapPort,
            imapSecurity: imapSecurity,
            smtpHost: smtpHost,
            smtpPort: smtpPort,
            smtpSecurity: smtpSecurity,
            username: normalizedEmail,
            appendToSent: appendToSent,
            preset: self,
            source: source ?? .preset(providerName: displayName)
        )
    }

    private static func normalizeHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }
}
