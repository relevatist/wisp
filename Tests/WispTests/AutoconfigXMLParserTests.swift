import Foundation
import Testing
@testable import WispCore

@Suite("AutoconfigXMLParser")
struct AutoconfigXMLParserTests {
    @Test("Parses valid config-v1.1.xml and expands EMAILADDRESS placeholder")
    func parsesValidXML() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <clientConfig version="1.1">
          <emailProvider id="example.com">
            <incomingServer type="imap">
              <hostname>imap.example.com</hostname>
              <port>993</port>
              <socketType>SSL</socketType>
              <username>%EMAILADDRESS%</username>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>smtp.example.com</hostname>
              <port>465</port>
              <socketType>SSL</socketType>
              <username>%EMAILADDRESS%</username>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """

        let parsed = AutoconfigXMLParser.parse(data: Data(xml.utf8), email: "Alice@Example.com")
        #expect(parsed?.imap == AutoconfigServer(hostname: "imap.example.com", port: 993, security: .tls, username: "alice@example.com"))
        #expect(parsed?.smtp == AutoconfigServer(hostname: "smtp.example.com", port: 465, security: .tls, username: "alice@example.com"))
        #expect(parsed?.username == "alice@example.com")
    }

    @Test("Prefers SSL over STARTTLS and expands EMAILLOCALPART")
    func prefersSSLOverStartTLS() {
        let xml = """
        <clientConfig version="1.1">
          <emailProvider id="example.org">
            <incomingServer type="pop3">
              <hostname>pop.example.org</hostname>
              <port>995</port>
              <socketType>SSL</socketType>
            </incomingServer>
            <incomingServer type="imap">
              <hostname>imap-starttls.example.org</hostname>
              <port>143</port>
              <socketType>STARTTLS</socketType>
              <username>%EMAILLOCALPART%</username>
            </incomingServer>
            <incomingServer type="imap">
              <hostname>imap-ssl.example.org</hostname>
              <port>993</port>
              <socketType>SSL</socketType>
              <username>%EMAILLOCALPART%</username>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>smtp-starttls.example.org</hostname>
              <port>587</port>
              <socketType>STARTTLS</socketType>
              <username>%EMAILLOCALPART%</username>
            </outgoingServer>
            <outgoingServer type="smtp">
              <hostname>smtp-ssl.example.org</hostname>
              <port>465</port>
              <socketType>SSL</socketType>
              <username>%EMAILLOCALPART%</username>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """

        let parsed = AutoconfigXMLParser.parse(data: Data(xml.utf8), email: "bob@example.org")
        #expect(parsed?.imap.hostname == "imap-ssl.example.org")
        #expect(parsed?.imap.port == 993)
        #expect(parsed?.imap.security == .tls)
        #expect(parsed?.smtp.hostname == "smtp-ssl.example.org")
        #expect(parsed?.smtp.port == 465)
        #expect(parsed?.smtp.security == .tls)
        #expect(parsed?.username == "bob")
    }

    @Test("Accepts STARTTLS when SSL is absent and rejects plain servers")
    func rejectsPlainAndAllowsStartTLS() {
        let xml = """
        <clientConfig version="1.1">
          <emailProvider id="example.net">
            <incomingServer type="imap">
              <hostname>imap-plain.example.net</hostname>
              <port>143</port>
              <socketType>plain</socketType>
            </incomingServer>
            <incomingServer type="imap">
              <hostname>imap.example.net</hostname>
              <port>143</port>
              <socketType>STARTTLS</socketType>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>smtp.example.net</hostname>
              <port>587</port>
              <socketType>STARTTLS</socketType>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """

        let parsed = AutoconfigXMLParser.parse(data: Data(xml.utf8), email: "carol@example.net")
        #expect(parsed?.imap.hostname == "imap.example.net")
        #expect(parsed?.imap.security == .starttls)
        #expect(parsed?.smtp.hostname == "smtp.example.net")
        #expect(parsed?.smtp.security == .starttls)
        #expect(parsed?.username == "carol@example.net")

        let plainOnly = """
        <clientConfig version="1.1">
          <emailProvider id="example.net">
            <incomingServer type="imap">
              <hostname>imap.example.net</hostname>
              <port>143</port>
              <socketType>plain</socketType>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>smtp.example.net</hostname>
              <port>25</port>
              <socketType>plain</socketType>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """

        #expect(AutoconfigXMLParser.parse(data: Data(plainOnly.utf8), email: "carol@example.net") == nil)
    }

    @Test("Handles malformed and incomplete XML cleanly")
    func handlesMalformedAndIncompleteXML() {
        #expect(AutoconfigXMLParser.parse(data: Data("<clientConfig>".utf8), email: "a@example.com") == nil)
        #expect(AutoconfigXMLParser.parse(data: Data("not xml".utf8), email: "a@example.com") == nil)
        #expect(AutoconfigXMLParser.parse(data: Data(), email: "a@example.com") == nil)

        let missingSMTP = """
        <clientConfig version="1.1">
          <emailProvider id="example.com">
            <incomingServer type="imap">
              <hostname>imap.example.com</hostname>
              <port>993</port>
              <socketType>SSL</socketType>
            </incomingServer>
          </emailProvider>
        </clientConfig>
        """
        #expect(AutoconfigXMLParser.parse(data: Data(missingSMTP.utf8), email: "a@example.com") == nil)

        let badPort = """
        <clientConfig version="1.1">
          <emailProvider id="example.com">
            <incomingServer type="imap">
              <hostname>imap.example.com</hostname>
              <port>abc</port>
              <socketType>SSL</socketType>
            </incomingServer>
            <outgoingServer type="smtp">
              <hostname>smtp.example.com</hostname>
              <port>465</port>
              <socketType>SSL</socketType>
            </outgoingServer>
          </emailProvider>
        </clientConfig>
        """
        #expect(AutoconfigXMLParser.parse(data: Data(badPort.utf8), email: "a@example.com") == nil)
    }
}
