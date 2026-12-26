import Foundation

public struct AutoconfigServer: Sendable, Equatable {
    public let hostname: String
    public let port: Int
    public let security: ConnectionSecurity
    public let username: String?

    public init(hostname: String, port: Int, security: ConnectionSecurity, username: String? = nil) {
        self.hostname = hostname
        self.port = port
        self.security = security
        self.username = username
    }
}

public struct ParsedAutoconfig: Sendable, Equatable {
    public let imap: AutoconfigServer
    public let smtp: AutoconfigServer
    public let username: String

    public init(imap: AutoconfigServer, smtp: AutoconfigServer, username: String) {
        self.imap = imap
        self.smtp = smtp
        self.username = username
    }
}

/// Parses Mozilla Thunderbird autoconfig XML (`config-v1.1.xml`).
public enum AutoconfigXMLParser {
    public static func parse(data: Data, email: String) -> ParsedAutoconfig? {
        guard !data.isEmpty,
              let normalized = MailAutoconfigService.normalizeEmail(email) else {
            return nil
        }

        let delegate = ParserDelegate(email: normalized.email, localPart: normalized.localPart)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false

        guard parser.parse(), !delegate.didEncounterError else {
            return nil
        }

        guard let imap = selectPreferredServer(from: delegate.imapServers),
              let smtp = selectPreferredServer(from: delegate.smtpServers) else {
            return nil
        }

        let username = imap.username ?? smtp.username ?? normalized.email
        return ParsedAutoconfig(imap: imap, smtp: smtp, username: username)
    }

    private static func selectPreferredServer(from servers: [AutoconfigServer]) -> AutoconfigServer? {
        servers.first { $0.security == .tls } ?? servers.first { $0.security == .starttls }
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        private enum ServerKind {
            case imap
            case smtp
        }

        private let email: String
        private let localPart: String

        private(set) var imapServers: [AutoconfigServer] = []
        private(set) var smtpServers: [AutoconfigServer] = []
        private(set) var didEncounterError = false

        private var activeServerKind: ServerKind?
        private var currentElement: String?
        private var textBuffer = ""

        private var hostname: String?
        private var portText: String?
        private var socketType: String?
        private var username: String?

        init(email: String, localPart: String) {
            self.email = email
            self.localPart = localPart
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.lowercased()
            let type = attributeDict["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if name == "incomingserver" && type == "imap" {
                beginServer(.imap)
            } else if name == "outgoingserver" && type == "smtp" {
                beginServer(.smtp)
            } else if activeServerKind != nil {
                currentElement = name
                textBuffer = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard activeServerKind != nil, currentElement != nil else { return }
            textBuffer.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let name = elementName.lowercased()
            guard let kind = activeServerKind else { return }

            if name == currentElement {
                let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                switch name {
                case "hostname": hostname = value
                case "port": portText = value
                case "sockettype": socketType = value
                case "username": username = value
                default: break
                }
                currentElement = nil
                textBuffer = ""
            }

            if (kind == .imap && name == "incomingserver") || (kind == .smtp && name == "outgoingserver") {
                commitServer(kind)
                activeServerKind = nil
                currentElement = nil
                textBuffer = ""
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            didEncounterError = true
        }

        private func beginServer(_ kind: ServerKind) {
            activeServerKind = kind
            currentElement = nil
            textBuffer = ""
            hostname = nil
            portText = nil
            socketType = nil
            username = nil
        }

        private func commitServer(_ kind: ServerKind) {
            guard let rawHost = hostname, !rawHost.isEmpty,
                  let rawPort = portText, let port = Int(rawPort), (1...65535).contains(port),
                  let security = parseSocketType(socketType) else {
                return
            }

            let expandedUsername = expandUsername(username)
            let server = AutoconfigServer(
                hostname: rawHost.lowercased(),
                port: port,
                security: security,
                username: expandedUsername
            )

            switch kind {
            case .imap: imapServers.append(server)
            case .smtp: smtpServers.append(server)
            }
        }

        private func parseSocketType(_ raw: String?) -> ConnectionSecurity? {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return nil
            }
            switch value {
            case "ssl": return .tls
            case "starttls": return .starttls
            default: return nil
            }
        }

        private func expandUsername(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty else { return nil }
            let expanded = raw
                .replacingOccurrences(of: "%EMAILADDRESS%", with: email)
                .replacingOccurrences(of: "%EMAILLOCALPART%", with: localPart)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return expanded.isEmpty ? nil : expanded
        }
    }
}
