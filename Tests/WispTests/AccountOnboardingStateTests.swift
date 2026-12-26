import Foundation
import Testing
@testable import WispCore

@Suite("AccountOnboardingState")
struct AccountOnboardingStateTests {
    private func makeExistingAccount() -> Account {
        Account(
            displayName: "Work",
            email: "alice@example.com",
            imapHost: "imap.custom.internal",
            imapPort: 1993,
            imapSecurity: .tls,
            smtpHost: "smtp.custom.internal",
            smtpPort: 1465,
            smtpSecurity: .starttls,
            username: "alice-work",
            appendToSent: false
        )
    }

    @Test("New account starts collapsed in auto-detect mode and expands on miss, custom, or test failure")
    func disclosureRulesNewAccount() {
        var state = AccountOnboardingState()
        #expect(state.providerSelection == .autoDetect)
        #expect(state.isServerSettingsExpanded == false)

        state.markDiscoveryMissed(domain: "unknown.example")
        #expect(state.isServerSettingsExpanded == true)

        // Subsequent successful auto-detection collapses it again.
        let preset = MailProviderPreset.preset(id: "gmail")!
        state.applyDiscoveredConfig(preset.discoveredConfig(email: "alice@gmail.com"))
        #expect(state.isServerSettingsExpanded == false)
        #expect(state.discoverySourceCaption == "Configured for Gmail")

        state.selectProvider(.custom)
        #expect(state.isServerSettingsExpanded == true)

        state.selectProvider(.preset(id: "fastmail"))
        #expect(state.isServerSettingsExpanded == false)

        state.markConnectionTestFailed()
        #expect(state.isServerSettingsExpanded == true)
    }

    @Test("Edit mode starts expanded and ignores auto-discovered configs")
    func editModeProtectsSavedServerSettings() {
        let existing = makeExistingAccount()
        var state = AccountOnboardingState(existingAccount: existing)

        #expect(state.isEditingExistingAccount == true)
        #expect(state.isServerSettingsExpanded == true)
        #expect(state.usernameEditedManually == true)
        #expect(state.shouldStartDiscovery(for: "alice@gmail.com") == false)

        let gmail = MailProviderPreset.preset(id: "gmail")!
        state.applyDiscoveredConfig(gmail.discoveredConfig(email: "alice@gmail.com"))
        #expect(state.imapHost == "imap.custom.internal")
        #expect(state.imapPortText == "1993")
        #expect(state.smtpHost == "smtp.custom.internal")
        #expect(state.smtpPortText == "1465")
        #expect(state.username == "alice-work")

        state.selectProvider(.preset(id: "gmail"))
        #expect(state.providerSelection == .custom)
        #expect(state.isServerSettingsExpanded == true)
        #expect(state.imapHost == "imap.custom.internal")
        #expect(state.imapPortText == "1993")
        #expect(state.smtpHost == "smtp.custom.internal")
        #expect(state.smtpPortText == "1465")
        #expect(state.username == "alice-work")
        #expect(state.appendToSent == false)
    }

    @Test("Manual server edits block auto-detection until a provider is explicitly selected")
    func manualServerEditGuard() {
        var state = AccountOnboardingState()
        state.updateEmail("alice@example.com")
        #expect(state.shouldStartDiscovery(for: state.email) == true)

        state.userEditedIMAPHost("mail.myhost.example")
        #expect(state.serverSettingsEditedManually == true)
        #expect(state.shouldStartDiscovery(for: "alice@gmail.com") == false)

        let gmail = MailProviderPreset.preset(id: "gmail")!
        state.applyDiscoveredConfig(gmail.discoveredConfig(email: "alice@gmail.com"))
        #expect(state.imapHost == "mail.myhost.example")

        state.selectProvider(.preset(id: "gmail"))
        #expect(state.serverSettingsEditedManually == false)
        #expect(state.imapHost == "imap.gmail.com")
        #expect(state.appendToSent == false)
    }

    @Test("Programmatic apply respects usernameEditedManually and preserves Proton Bridge ports")
    func programmaticApplyPreservesUsernameAndNonDefaultPorts() {
        var state = AccountOnboardingState()
        state.updateEmail("alice@example.com")
        #expect(state.username == "alice@example.com")
        #expect(state.usernameEditedManually == false)

        // Programmatic Proton Mail Bridge selection preserves 1143 / 1025 even if onChange fires.
        state.selectProvider(.preset(id: "proton-bridge"))
        state.userChangedIMAPSecurity(from: .tls, to: .starttls)
        state.userChangedSMTPSecurity(from: .tls, to: .starttls)
        #expect(state.imapHost == "127.0.0.1")
        #expect(state.imapPortText == "1143")
        #expect(state.imapSecurity == .starttls)
        #expect(state.smtpHost == "127.0.0.1")
        #expect(state.smtpPortText == "1025")
        #expect(state.smtpSecurity == .starttls)
        #expect(state.serverSettingsEditedManually == false)
        #expect(state.usernameEditedManually == false)

        // Manual username edit survives subsequent auto-discovery.
        state.userEditedUsername("custom-login")
        #expect(state.usernameEditedManually == true)

        // Switch back to a TLS preset, then auto-detect a STARTTLS server on non-default port 993.
        state.selectProvider(.preset(id: "gmail"))
        #expect(state.imapSecurity == .tls)

        state.selectProvider(.autoDetect)
        let config = DiscoveredMailConfig(
            imapHost: "imap.example.org",
            imapPort: 993,
            imapSecurity: .starttls,
            smtpHost: "smtp.example.org",
            smtpPort: 587,
            smtpSecurity: .starttls,
            username: "auto-user",
            appendToSent: true,
            preset: nil,
            source: .domainAutoconfig(domain: "example.org")
        )
        state.applyDiscoveredConfig(config)
        #expect(state.username == "custom-login")
        #expect(state.imapPortText == "993")
        #expect(state.serverSettingsEditedManually == false)

        // Delayed SwiftUI onChange for the programmatic apply must not rewrite 993 -> 143 or trip manual edit.
        state.userChangedIMAPSecurity(from: .tls, to: .starttls)
        #expect(state.imapPortText == "993")
        #expect(state.serverSettingsEditedManually == false)

        // A subsequent real user change rewrites default port 993 -> 143 -> 993 and marks edited manually.
        state.userChangedIMAPSecurity(from: .starttls, to: .tls)
        #expect(state.serverSettingsEditedManually == true)
        state.userChangedIMAPSecurity(from: .tls, to: .starttls)
        #expect(state.imapPortText == "143")
    }

    @Test("Programmatic local-part username apply does not trip usernameEditedManually")
    func programmaticLocalPartUsernameDoesNotTripManualEdit() {
        var state = AccountOnboardingState()
        state.updateEmail("alice@example.org")
        #expect(state.usernameEditedManually == false)

        let first = DiscoveredMailConfig(
            imapHost: "imap.example.org",
            imapPort: 993,
            imapSecurity: .tls,
            smtpHost: "smtp.example.org",
            smtpPort: 465,
            smtpSecurity: .tls,
            username: "alice",
            appendToSent: true,
            preset: nil,
            source: .domainAutoconfig(domain: "example.org")
        )
        state.applyDiscoveredConfig(first)
        #expect(state.username == "alice")
        #expect(state.usernameEditedManually == false)

        let second = DiscoveredMailConfig(
            imapHost: "imap2.example.org",
            imapPort: 993,
            imapSecurity: .tls,
            smtpHost: "smtp2.example.org",
            smtpPort: 465,
            smtpSecurity: .tls,
            username: "alice@example.org",
            appendToSent: true,
            preset: nil,
            source: .dnsSRV(domain: "example.org")
        )
        state.applyDiscoveredConfig(second)
        #expect(state.username == "alice@example.org")
        #expect(state.usernameEditedManually == false)
    }
}
