import Foundation
import Testing
@testable import WispCore

private actor StubHTTPFetcher: AutoconfigHTTPFetching {
    private let responses: [String: Result<Data, any Error>]
    private(set) var requestedURLs: [URL] = []

    init(responses: [String: Result<Data, any Error>] = [:]) {
        self.responses = responses
    }

    func fetch(url: URL, timeout: TimeInterval) async throws -> Data {
        requestedURLs.append(url)
        if let result = responses[url.absoluteString] {
            return try result.get()
        }
        throw AutoconfigHTTPError.httpStatus(404)
    }
}

private actor StubDNSQuerier: DNSRecordQuerying {
    private let srvResponses: [String: Result<[SRVRecord], any Error>]
    private let mxResponses: [String: Result<[MXRecord], any Error>]
    private(set) var queriedSRVNames: [String] = []
    private(set) var queriedMXDomains: [String] = []

    init(
        srv: [String: Result<[SRVRecord], any Error>] = [:],
        mx: [String: Result<[MXRecord], any Error>] = [:]
    ) {
        self.srvResponses = srv
        self.mxResponses = mx
    }

    func querySRV(name: String, timeout: TimeInterval) async throws -> [SRVRecord] {
        queriedSRVNames.append(name)
        if let result = srvResponses[name] {
            return try result.get()
        }
        return []
    }

    func queryMX(domain: String, timeout: TimeInterval) async throws -> [MXRecord] {
        queriedMXDomains.append(domain)
        if let result = mxResponses[domain] {
            return try result.get()
        }
        return []
    }
}

private actor SlowHTTPFetcher: AutoconfigHTTPFetching {
    func fetch(url: URL, timeout: TimeInterval) async throws -> Data {
        try await Task.sleep(for: .seconds(10))
        return Data()
    }
}

@Suite("MailAutoconfigService")
struct MailAutoconfigServiceTests {
    private func xmlConfig(
        imapHost: String = "imap.custom.org",
        imapPort: Int = 993,
        imapSocket: String = "SSL",
        smtpHost: String = "smtp.custom.org",
        smtpPort: Int = 465,
        smtpSocket: String = "SSL",
        username: String = "%EMAILADDRESS%"
    ) -> Data {
        let xml = """
        <clientConfig version="1.1">
          <emailProvider id="custom.org">
            <incomingServer type="imap">
              <hostname>\(imapHost)</hostname>
              <port>\(imapPort)</port>
              <socketType>\(imapSocket)</socketType>
              <username>\(username)</username>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>\(smtpHost)</hostname>
              <port>\(smtpPort)</port>
              <socketType>\(smtpSocket)</socketType>
              <username>\(username)</username>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """
        return Data(xml.utf8)
    }

    @Test("Layer 1 returns preset immediately without network or DNS queries")
    func presetSkipsNetworkAndDNS() async {
        let http = StubHTTPFetcher()
        let dns = StubDNSQuerier()
        let service = MailAutoconfigService(httpFetcher: http, dnsQuerier: dns)

        let config = await service.discover(email: "Alice@Gmail.com")
        #expect(config?.source == .preset(providerName: "Gmail"))
        #expect(config?.imapHost == "imap.gmail.com")
        #expect(config?.smtpHost == "smtp.gmail.com")
        #expect(config?.username == "alice@gmail.com")
        #expect(config?.appendToSent == false)
        #expect(config?.preset?.id == "gmail")
        #expect(await http.requestedURLs.isEmpty)
        #expect(await dns.queriedSRVNames.isEmpty)
        #expect(await dns.queriedMXDomains.isEmpty)
    }

    @Test("Proton Mail Bridge preset returns loopback config for Proton domains and MX")
    func protonPresetBypassesRemoteHostCheckWhileRemoteRemainsRejected() async {
        let http = StubHTTPFetcher()
        let dns = StubDNSQuerier()
        let service = MailAutoconfigService(httpFetcher: http, dnsQuerier: dns)

        for domain in ["proton.me", "protonmail.com", "protonmail.ch", "pm.me"] {
            let config = await service.discover(email: "alice@\(domain)")
            #expect(config?.source == .preset(providerName: "Proton Mail Bridge"))
            #expect(config?.imapHost == "127.0.0.1")
            #expect(config?.imapPort == 1143)
            #expect(config?.imapSecurity == .starttls)
            #expect(config?.smtpHost == "127.0.0.1")
            #expect(config?.smtpPort == 1025)
            #expect(config?.smtpSecurity == .starttls)
            #expect(config?.username == "alice@\(domain)")
            #expect(config?.preset?.id == "proton-bridge")
        }
        #expect(await http.requestedURLs.isEmpty)
        #expect(await dns.queriedSRVNames.isEmpty)
        #expect(await dns.queriedMXDomains.isEmpty)

        for mxHost in ["mail.protonmail.ch", "mailsec.protonmail.ch."] {
            let mxDNS = StubDNSQuerier(mx: [
                "example.org": .success([MXRecord(preference: 10, exchange: mxHost)]),
            ])
            let mxService = MailAutoconfigService(httpFetcher: http, dnsQuerier: mxDNS)
            let mxConfig = await mxService.discover(email: "alice@example.org")
            #expect(mxConfig?.source == .dnsMXPreset(providerName: "Proton Mail Bridge", domain: "example.org"))
            #expect(mxConfig?.imapHost == "127.0.0.1")
            #expect(mxConfig?.imapPort == 1143)
            #expect(mxConfig?.smtpHost == "127.0.0.1")
            #expect(mxConfig?.smtpPort == 1025)
            #expect(mxConfig?.preset?.id == "proton-bridge")
        }

        let loopbackHTTP = StubHTTPFetcher(responses: [
            "https://autoconfig.untrusted.org/mail/config-v1.1.xml": .success(xmlConfig(imapHost: "127.0.0.1", smtpHost: "127.0.0.1")),
        ])
        let loopbackDNS = StubDNSQuerier(srv: [
            "_imaps._tcp.untrusted.org": .success([SRVRecord(priority: 0, weight: 1, port: 1143, target: "127.0.0.1")]),
            "_submissions._tcp.untrusted.org": .success([SRVRecord(priority: 0, weight: 1, port: 1025, target: "127.0.0.1")]),
        ])
        let loopbackService = MailAutoconfigService(httpFetcher: loopbackHTTP, dnsQuerier: loopbackDNS)
        #expect(await loopbackService.discover(email: "alice@untrusted.org") == nil)
    }

    @Test("Layer 2 tries autoconfig subdomain before well-known URL")
    func xmlAutoconfigPrecedence() async {
        let http = StubHTTPFetcher(responses: [
            "https://custom.org/.well-known/autoconfig/mail/config-v1.1.xml": .success(xmlConfig(imapHost: "wellknown.custom.org")),
        ])
        let dns = StubDNSQuerier()
        let service = MailAutoconfigService(httpFetcher: http, dnsQuerier: dns)

        let config = await service.discover(email: "user@custom.org")
        let urls = await http.requestedURLs.map(\.absoluteString)
        #expect(urls == [
            "https://autoconfig.custom.org/mail/config-v1.1.xml",
            "https://custom.org/.well-known/autoconfig/mail/config-v1.1.xml",
        ])
        #expect(config?.source == .domainAutoconfig(domain: "custom.org"))
        #expect(config?.imapHost == "wellknown.custom.org")
        #expect(config?.appendToSent == true)
        #expect(config?.preset == nil)
        #expect(await dns.queriedSRVNames.isEmpty)
    }

    @Test("Validation rejection in XML falls through to SRV")
    func invalidXMLFallsThroughToSRV() async {
        let http = StubHTTPFetcher(responses: [
            "https://autoconfig.custom.org/mail/config-v1.1.xml": .success(xmlConfig(imapHost: "127.0.0.1")),
            "https://custom.org/.well-known/autoconfig/mail/config-v1.1.xml": .success(xmlConfig(imapHost: "localhost")),
        ])
        let dns = StubDNSQuerier(srv: [
            "_imaps._tcp.custom.org": .success([SRVRecord(priority: 0, weight: 1, port: 993, target: "imap.custom.org")]),
            "_submissions._tcp.custom.org": .success([SRVRecord(priority: 0, weight: 1, port: 465, target: "smtp.custom.org")]),
        ])
        let service = MailAutoconfigService(httpFetcher: http, dnsQuerier: dns)

        let config = await service.discover(email: "user@custom.org")
        #expect(config?.source == .dnsSRV(domain: "custom.org"))
        #expect(config?.imapHost == "imap.custom.org")
        #expect(config?.imapSecurity == .tls)
        #expect(config?.smtpHost == "smtp.custom.org")
        #expect(config?.smtpSecurity == .tls)
        #expect(config?.appendToSent == true)
    }

    @Test("SRV uses _submission._tcp STARTTLS fallback and rejects loopback falling through to MX")
    func srvFallbackAndMXPresetMatch() async {
        let http = StubHTTPFetcher()
        let dnsSubmission = StubDNSQuerier(srv: [
            "_imaps._tcp.example.org": .success([SRVRecord(priority: 10, weight: 1, port: 993, target: "imap.example.org")]),
            "_submissions._tcp.example.org": .success([]),
            "_submission._tcp.example.org": .success([SRVRecord(priority: 10, weight: 1, port: 587, target: "smtp.example.org")]),
        ])
        let submissionService = MailAutoconfigService(httpFetcher: http, dnsQuerier: dnsSubmission)
        let srvConfig = await submissionService.discover(email: "user@example.org")
        #expect(srvConfig?.source == .dnsSRV(domain: "example.org"))
        #expect(srvConfig?.smtpPort == 587)
        #expect(srvConfig?.smtpSecurity == .starttls)

        let dnsMX = StubDNSQuerier(
            srv: [
                "_imaps._tcp.company.com": .success([SRVRecord(priority: 0, weight: 1, port: 993, target: "169.254.1.10")]),
                "_submissions._tcp.company.com": .success([SRVRecord(priority: 0, weight: 1, port: 465, target: "::1")]),
            ],
            mx: [
                "company.com": .success([MXRecord(preference: 1, exchange: "aspmx.l.google.com.")]),
            ]
        )
        let mxService = MailAutoconfigService(httpFetcher: http, dnsQuerier: dnsMX)
        let mxConfig = await mxService.discover(email: "alice@company.com")
        #expect(mxConfig?.source == .dnsMXPreset(providerName: "Gmail", domain: "company.com"))
        #expect(mxConfig?.imapHost == "imap.gmail.com")
        #expect(mxConfig?.appendToSent == false)
        #expect(mxConfig?.preset?.id == "gmail")
    }

    @Test("Remote host validator rejects loopback, link-local, empty, and malformed hosts")
    func remoteHostValidation() {
        #expect(MailAutoconfigService.isValidRemoteHost("imap.example.com") == true)
        #expect(MailAutoconfigService.isValidRemoteHost("imap.example.com.") == true)
        #expect(MailAutoconfigService.isValidRemoteHost("") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("   ") == false)
        #expect(MailAutoconfigService.isValidRemoteHost(".") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("imap example.com") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("localhost") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("mail.localhost") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("127.0.0.1") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("127.42.0.9") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("::1") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("[::1]") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("::ffff:127.0.0.1") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("169.254.169.254") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("0.0.0.0") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("fe80::1") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("127.1") == false)
        #expect(MailAutoconfigService.isValidRemoteHost("bad..example.com") == false)
    }

    @Test("Returns nil on task cancellation")
    func returnsNilOnCancellation() async {
        let service = MailAutoconfigService(httpFetcher: SlowHTTPFetcher(), dnsQuerier: StubDNSQuerier())
        let task = Task {
            await service.discover(email: "user@slow-example.org")
        }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let result = await task.value
        #expect(result == nil)
    }

    @Test("Redirect URL validator requires HTTPS and rejects loopback or link-local hosts")
    func redirectURLValidation() {
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "https://mail.example.org/config.xml")) == true)
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "http://mail.example.org/config.xml")) == false)
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "https://127.0.0.1/config.xml")) == false)
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "https://localhost/config.xml")) == false)
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "https://169.254.169.254/latest/meta-data")) == false)
        #expect(MailAutoconfigService.isAllowedRedirectURL(URL(string: "https://[::1]/config.xml")) == false)
        #expect(MailAutoconfigService.isAllowedRedirectURL(nil) == false)
    }

    @Test("URLSessionAutoconfigFetcher rejects non-HTTPS URLs")
    func httpFetcherRejectsNonHTTPS() async {
        let fetcher = URLSessionAutoconfigFetcher()
        let url = URL(string: "http://example.com/mail/config-v1.1.xml")!
        await #expect(throws: AutoconfigHTTPError.nonHTTPS) {
            _ = try await fetcher.fetch(url: url, timeout: 1)
        }
    }

    @Test("DNSSDRecordQuerier rejects invalid names and non-positive timeouts")
    func dnssdQuerierInputValidation() async {
        let querier = DNSSDRecordQuerier()
        await #expect(throws: DNSQueryError.invalidName) {
            _ = try await querier.querySRV(name: "   ", timeout: 1)
        }
        await #expect(throws: DNSQueryError.invalidName) {
            _ = try await querier.queryMX(domain: "bad name.example", timeout: 1)
        }
        await #expect(throws: DNSQueryError.invalidTimeout) {
            _ = try await querier.querySRV(name: "_imaps._tcp.example.com", timeout: 0)
        }
        await #expect(throws: DNSQueryError.invalidTimeout) {
            _ = try await querier.queryMX(domain: "example.com", timeout: -1)
        }
    }
}
