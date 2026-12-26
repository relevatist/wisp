import Foundation

public enum ProviderSelection: Sendable, Equatable, Hashable {
    case autoDetect
    case preset(id: String)
    case custom
}

/// Pure form-state helper governing provider selection, auto-discovery guards,
/// Server Settings disclosure, and programmatic config application.
public struct AccountOnboardingState: Sendable, Equatable {
    public let isEditingExistingAccount: Bool
    public var providerSelection: ProviderSelection
    public var isServerSettingsExpanded: Bool
    public var serverSettingsEditedManually: Bool
    public var usernameEditedManually: Bool
    public var isDiscovering: Bool
    public var discoveryStatusMessage: String?
    public var discoverySourceCaption: String?
    public var activePreset: MailProviderPreset?

    public var email: String
    public var username: String
    public var imapHost: String
    public var imapPortText: String
    public var imapSecurity: ConnectionSecurity
    public var smtpHost: String
    public var smtpPortText: String
    public var smtpSecurity: ConnectionSecurity
    public var appendToSent: Bool

    private var pendingProgrammaticIMAPSecurity: ConnectionSecurity?
    private var pendingProgrammaticSMTPSecurity: ConnectionSecurity?

    public init(existingAccount: Account? = nil) {
        if let account = existingAccount {
            self.isEditingExistingAccount = true
            self.providerSelection = .custom
            self.isServerSettingsExpanded = true
            self.serverSettingsEditedManually = false
            self.usernameEditedManually = true
            self.email = account.email
            self.username = account.username
            self.imapHost = account.imapHost
            self.imapPortText = String(account.imapPort)
            self.imapSecurity = account.imapSecurity
            self.smtpHost = account.smtpHost
            self.smtpPortText = String(account.smtpPort)
            self.smtpSecurity = account.smtpSecurity
            self.appendToSent = account.appendToSent
        } else {
            self.isEditingExistingAccount = false
            self.providerSelection = .autoDetect
            self.isServerSettingsExpanded = false
            self.serverSettingsEditedManually = false
            self.usernameEditedManually = false
            self.email = ""
            self.username = ""
            self.imapHost = ""
            self.imapPortText = "993"
            self.imapSecurity = .tls
            self.smtpHost = ""
            self.smtpPortText = "465"
            self.smtpSecurity = .tls
            self.appendToSent = true
        }
        self.isDiscovering = false
        self.discoveryStatusMessage = nil
        self.discoverySourceCaption = nil
        self.activePreset = nil
        self.pendingProgrammaticIMAPSecurity = nil
        self.pendingProgrammaticSMTPSecurity = nil
    }

    public func shouldStartDiscovery(for email: String) -> Bool {
        guard !isEditingExistingAccount,
              providerSelection == .autoDetect,
              !serverSettingsEditedManually,
              let parts = MailAutoconfigService.normalizeEmail(email),
              parts.domain.contains("."),
              MailAutoconfigService.isValidRemoteHost(parts.domain) else {
            return false
        }
        return true
    }

    public mutating func updateEmail(_ newEmail: String) {
        email = newEmail
        if !isEditingExistingAccount && !usernameEditedManually {
            username = newEmail
        }
        if !isEditingExistingAccount,
           providerSelection == .autoDetect,
           !serverSettingsEditedManually,
           !shouldStartDiscovery(for: newEmail) {
            isDiscovering = false
            discoveryStatusMessage = nil
            discoverySourceCaption = nil
            activePreset = nil
        }
    }

    public mutating func selectProvider(_ selection: ProviderSelection) {
        guard !isEditingExistingAccount else { return }

        providerSelection = selection
        isDiscovering = false
        discoveryStatusMessage = nil
        serverSettingsEditedManually = false

        switch selection {
        case .autoDetect:
            activePreset = nil
            discoverySourceCaption = nil
        case .custom:
            activePreset = nil
            discoverySourceCaption = nil
            isServerSettingsExpanded = true
        case .preset(let id):
            guard let preset = MailProviderPreset.preset(id: id) else {
                activePreset = nil
                discoverySourceCaption = nil
                isServerSettingsExpanded = true
                return
            }
            applyProgrammatically(preset.discoveredConfig(email: email))
            isServerSettingsExpanded = false
        }
    }

    public mutating func applyDiscoveredConfig(_ config: DiscoveredMailConfig) {
        guard !isEditingExistingAccount,
              providerSelection == .autoDetect,
              !serverSettingsEditedManually else {
            return
        }
        isDiscovering = false
        discoveryStatusMessage = nil
        applyProgrammatically(config)
        isServerSettingsExpanded = false
    }

    public mutating func markDiscoveryStarted(domain: String) {
        guard !isEditingExistingAccount,
              providerSelection == .autoDetect,
              !serverSettingsEditedManually else {
            return
        }
        isDiscovering = true
        discoveryStatusMessage = "Looking up mail servers for \(domain)..."
    }

    public mutating func markDiscoveryMissed(domain: String) {
        guard !isEditingExistingAccount,
              providerSelection == .autoDetect,
              !serverSettingsEditedManually else {
            return
        }
        isDiscovering = false
        discoveryStatusMessage = nil
        activePreset = nil
        discoverySourceCaption = "Could not detect mail servers for \(domain). Enter settings manually."
        isServerSettingsExpanded = true
    }

    public mutating func markConnectionTestFailed() {
        isServerSettingsExpanded = true
    }

    // Call these handlers only from user-initiated Binding setters, not delayed SwiftUI onChange hooks.
    public mutating func userEditedUsername(_ newValue: String) {
        username = newValue
        if newValue != email {
            usernameEditedManually = true
        }
    }

    private mutating func markServerSettingsEditedManually() {
        serverSettingsEditedManually = true
        isDiscovering = false
        discoveryStatusMessage = nil
    }

    public mutating func userEditedIMAPHost(_ newValue: String) {
        imapHost = newValue
        markServerSettingsEditedManually()
    }

    public mutating func userEditedIMAPPortText(_ newValue: String) {
        imapPortText = newValue
        markServerSettingsEditedManually()
    }

    public mutating func userEditedSMTPHost(_ newValue: String) {
        smtpHost = newValue
        markServerSettingsEditedManually()
    }

    public mutating func userEditedSMTPPortText(_ newValue: String) {
        smtpPortText = newValue
        markServerSettingsEditedManually()
    }

    public mutating func userEditedAppendToSent(_ newValue: Bool) {
        appendToSent = newValue
        markServerSettingsEditedManually()
    }

    public mutating func userChangedIMAPSecurity(from oldValue: ConnectionSecurity, to newValue: ConnectionSecurity) {
        if pendingProgrammaticIMAPSecurity == newValue {
            pendingProgrammaticIMAPSecurity = nil
            return
        }
        pendingProgrammaticIMAPSecurity = nil
        imapSecurity = newValue
        markServerSettingsEditedManually()
        if oldValue == .tls && newValue == .starttls && imapPortText == "993" {
            imapPortText = "143"
        } else if oldValue == .starttls && newValue == .tls && imapPortText == "143" {
            imapPortText = "993"
        }
    }

    public mutating func userChangedSMTPSecurity(from oldValue: ConnectionSecurity, to newValue: ConnectionSecurity) {
        if pendingProgrammaticSMTPSecurity == newValue {
            pendingProgrammaticSMTPSecurity = nil
            return
        }
        pendingProgrammaticSMTPSecurity = nil
        smtpSecurity = newValue
        markServerSettingsEditedManually()
        if oldValue == .tls && newValue == .starttls && smtpPortText == "465" {
            smtpPortText = "587"
        } else if oldValue == .starttls && newValue == .tls && smtpPortText == "587" {
            smtpPortText = "465"
        }
    }

    public static func caption(for source: DiscoverySource) -> String {
        switch source {
        case .preset(let providerName):
            return "Configured for \(providerName)"
        case .domainAutoconfig(let domain):
            return "Discovered via autoconfig for \(domain)"
        case .dnsSRV(let domain):
            return "Discovered via DNS SRV for \(domain)"
        case .dnsMXPreset(let providerName, let domain):
            return "Matched \(providerName) via MX for \(domain)"
        }
    }

    private mutating func applyProgrammatically(_ config: DiscoveredMailConfig) {
        if imapSecurity != config.imapSecurity {
            pendingProgrammaticIMAPSecurity = config.imapSecurity
        } else {
            pendingProgrammaticIMAPSecurity = nil
        }
        if smtpSecurity != config.smtpSecurity {
            pendingProgrammaticSMTPSecurity = config.smtpSecurity
        } else {
            pendingProgrammaticSMTPSecurity = nil
        }

        imapHost = config.imapHost
        imapPortText = String(config.imapPort)
        imapSecurity = config.imapSecurity
        smtpHost = config.smtpHost
        smtpPortText = String(config.smtpPort)
        smtpSecurity = config.smtpSecurity
        appendToSent = config.appendToSent

        if !usernameEditedManually {
            username = config.username
        }

        activePreset = config.preset
        discoverySourceCaption = Self.caption(for: config.source)
    }
}
