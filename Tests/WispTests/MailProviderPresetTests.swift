import Foundation
import Testing
@testable import WispCore

@Suite("MailProviderPreset")
struct MailProviderPresetTests {
    @Test("Matches built-in providers by domain case-insensitively")
    func matchesByDomain() {
        #expect(MailProviderPreset.match(domain: "gmail.com")?.id == "gmail")
        #expect(MailProviderPreset.match(domain: "GOOGLEMAIL.COM")?.id == "gmail")
        #expect(MailProviderPreset.match(domain: " icloud.com. ")?.id == "icloud")
        #expect(MailProviderPreset.match(domain: "me.com")?.id == "icloud")
        #expect(MailProviderPreset.match(domain: "mac.com")?.id == "icloud")
        #expect(MailProviderPreset.match(domain: "fastmail.com")?.id == "fastmail")
        #expect(MailProviderPreset.match(domain: "fastmail.fm")?.id == "fastmail")
        #expect(MailProviderPreset.match(domain: "yahoo.com")?.id == "yahoo")
        #expect(MailProviderPreset.match(domain: "ymail.com")?.id == "yahoo")
        #expect(MailProviderPreset.match(domain: "rocketmail.com")?.id == "yahoo")
        #expect(MailProviderPreset.match(domain: "proton.me")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(domain: "PROTONMAIL.COM")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(domain: "protonmail.ch")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(domain: "pm.me")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(domain: "example.com") == nil)
        #expect(MailProviderPreset.match(domain: "") == nil)
    }

    @Test("Matches custom-domain providers by MX suffix without false positives")
    func matchesByMXSuffix() {
        #expect(MailProviderPreset.match(mxHost: "aspmx.l.google.com.")?.id == "gmail")
        #expect(MailProviderPreset.match(mxHost: "ALT1.ASPMX.L.GOOGLEMAIL.COM")?.id == "gmail")
        #expect(MailProviderPreset.match(mxHost: "mx01.mail.icloud.com")?.id == "icloud")
        #expect(MailProviderPreset.match(mxHost: "in1-smtp.messagingengine.com.")?.id == "fastmail")
        #expect(MailProviderPreset.match(mxHost: "mail.protonmail.ch")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(mxHost: "mailsec.protonmail.ch.")?.id == "proton-bridge")
        #expect(MailProviderPreset.match(mxHost: "evilprotonmail.ch") == nil)
        #expect(MailProviderPreset.match(mxHost: "evilgoogle.com") == nil)
        #expect(MailProviderPreset.match(mxHost: "mail.example.com") == nil)
        #expect(MailProviderPreset.match(mxHost: ".") == nil)
    }

    @Test("Proton Mail Bridge matches Proton domains and MX with loopback STARTTLS settings")
    func protonMailBridgePreset() {
        let proton = MailProviderPreset.all.first { $0.id == "proton-bridge" }
        #expect(proton != nil)
        #expect(proton?.domains == ["proton.me", "protonmail.com", "protonmail.ch", "pm.me"])
        #expect(proton?.mxSuffixes == [".protonmail.ch"])
        #expect(proton?.imapHost == "127.0.0.1")
        #expect(proton?.imapPort == 1143)
        #expect(proton?.imapSecurity == .starttls)
        #expect(proton?.smtpHost == "127.0.0.1")
        #expect(proton?.smtpPort == 1025)
        #expect(proton?.smtpSecurity == .starttls)
        #expect(proton?.appendToSent == false)
        #expect(proton?.passwordPlaceholder == "Bridge password")
        #expect(proton?.passwordGuidance?.isEmpty == false)
        #expect(proton?.helpURL?.scheme == "https")
    }

    @Test("Preset server defaults and appendToSent match specification")
    func presetDefaultsAndGuidance() {
        let gmail = MailProviderPreset.preset(id: "gmail")
        #expect(gmail?.imapHost == "imap.gmail.com")
        #expect(gmail?.imapPort == 993)
        #expect(gmail?.imapSecurity == .tls)
        #expect(gmail?.smtpHost == "smtp.gmail.com")
        #expect(gmail?.smtpPort == 465)
        #expect(gmail?.smtpSecurity == .tls)
        #expect(gmail?.appendToSent == false)
        #expect(gmail?.passwordPlaceholder == "App password")

        let icloud = MailProviderPreset.preset(id: "icloud")
        #expect(icloud?.imapHost == "imap.mail.me.com")
        #expect(icloud?.imapPort == 993)
        #expect(icloud?.imapSecurity == .tls)
        #expect(icloud?.smtpHost == "smtp.mail.me.com")
        #expect(icloud?.smtpPort == 587)
        #expect(icloud?.smtpSecurity == .starttls)
        #expect(icloud?.appendToSent == true)
        #expect(icloud?.passwordPlaceholder == "App password")

        let fastmail = MailProviderPreset.preset(id: "fastmail")
        #expect(fastmail?.appendToSent == false)
        #expect(fastmail?.imapHost == "imap.fastmail.com")
        #expect(fastmail?.smtpHost == "smtp.fastmail.com")
        #expect(fastmail?.passwordPlaceholder == "App password")

        let yahoo = MailProviderPreset.preset(id: "yahoo")
        #expect(yahoo?.appendToSent == false)
        #expect(yahoo?.imapHost == "imap.mail.yahoo.com")
        #expect(yahoo?.smtpHost == "smtp.mail.yahoo.com")
        #expect(yahoo?.passwordPlaceholder == "App password")

        for preset in MailProviderPreset.all {
            #expect(preset.passwordGuidance?.isEmpty == false)
            #expect(preset.helpURL?.scheme == "https")
        }
    }
}
