import Darwin
import Foundation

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

    public init(
        imapHost: String,
        imapPort: Int,
        imapSecurity: ConnectionSecurity,
        smtpHost: String,
        smtpPort: Int,
        smtpSecurity: ConnectionSecurity,
        username: String,
        appendToSent: Bool,
        preset: MailProviderPreset?,
        source: DiscoverySource
    ) {
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapSecurity = imapSecurity
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpSecurity = smtpSecurity
        self.username = username
        self.appendToSent = appendToSent
        self.preset = preset
        self.source = source
    }
}

public protocol AutoconfigHTTPFetching: Sendable {
    func fetch(url: URL, timeout: TimeInterval) async throws -> Data
}

public protocol DNSRecordQuerying: Sendable {
    func querySRV(name: String, timeout: TimeInterval) async throws -> [SRVRecord]
    func queryMX(domain: String, timeout: TimeInterval) async throws -> [MXRecord]
}

public enum AutoconfigHTTPError: Error, Sendable, Equatable {
    case nonHTTPS
    case invalidResponse
    case httpStatus(Int)
    case responseTooLarge
}

public struct URLSessionAutoconfigFetcher: AutoconfigHTTPFetching, Sendable {
    public static let maxResponseBytes = 256 * 1024

    public init() {}

    public func fetch(url: URL, timeout: TimeInterval) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else {
            throw AutoconfigHTTPError.nonHTTPS
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false

        let delegate = HTTPSOnlyRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/xml, text/xml", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AutoconfigHTTPError.invalidResponse
        }
        guard MailAutoconfigService.isAllowedRedirectURL(http.url) else {
            throw AutoconfigHTTPError.nonHTTPS
        }
        guard (200...299).contains(http.statusCode) else {
            throw AutoconfigHTTPError.httpStatus(http.statusCode)
        }
        if http.expectedContentLength > Int64(Self.maxResponseBytes) {
            throw AutoconfigHTTPError.responseTooLarge
        }

        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(min(Self.maxResponseBytes, Int(http.expectedContentLength)))
        }
        for try await byte in bytes {
            if data.count >= Self.maxResponseBytes {
                throw AutoconfigHTTPError.responseTooLarge
            }
            data.append(byte)
        }
        return data
    }
}

private final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if MailAutoconfigService.isAllowedRedirectURL(request.url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public struct MailAutoconfigService: Sendable {
    public static let defaultTimeout: TimeInterval = 4

    private let httpFetcher: any AutoconfigHTTPFetching
    private let dnsQuerier: any DNSRecordQuerying
    private let timeout: TimeInterval

    public init(
        httpFetcher: any AutoconfigHTTPFetching = URLSessionAutoconfigFetcher(),
        dnsQuerier: any DNSRecordQuerying = DNSSDRecordQuerier(),
        timeout: TimeInterval = defaultTimeout
    ) {
        self.httpFetcher = httpFetcher
        self.dnsQuerier = dnsQuerier
        self.timeout = timeout
    }

    /// Returns nil on miss, network/parse error, validation rejection, or cancellation.
    /// Never throws blocking errors to the UI.
    /// Intentionally skips Mozilla central ISPDB to avoid leaking the user's domain to a third party.
    public func discover(email: String) async -> DiscoveredMailConfig? {
        guard let parts = Self.normalizeEmail(email),
              parts.domain.contains("."),
              Self.isValidRemoteHost(parts.domain),
              !Task.isCancelled else {
            return nil
        }

        let domain = parts.domain

        // 1. Built-in domain preset (instant).
        if let preset = MailProviderPreset.match(domain: domain) {
            WispLog.info(.autoconfig, "source=preset provider=\(preset.id) domain=\(domain)")
            return preset.discoveredConfig(email: parts.email)
        }

        guard !Task.isCancelled else { return nil }

        // 2. Domain-hosted HTTPS autoconfig XML.
        if let xmlConfig = await discoverViaXML(email: parts.email, domain: domain) {
            return xmlConfig
        }

        guard !Task.isCancelled else { return nil }

        // 3. RFC 6186 DNS SRV lookup.
        if let srvConfig = await discoverViaSRV(email: parts.email, domain: domain) {
            return srvConfig
        }

        guard !Task.isCancelled else { return nil }

        // 4. DNS MX lookup matched against known provider suffixes.
        return await discoverViaMX(email: parts.email, domain: domain)
    }

    private func discoverViaXML(email: String, domain: String) async -> DiscoveredMailConfig? {
        let candidates = [
            URL(string: "https://autoconfig.\(domain)/mail/config-v1.1.xml"),
            URL(string: "https://\(domain)/.well-known/autoconfig/mail/config-v1.1.xml"),
        ].compactMap { $0 }

        for (index, url) in candidates.enumerated() {
            if Task.isCancelled { return nil }
            let probe = index == 0 ? "subdomain" : "well-known"

            let data: Data
            do {
                data = try await httpFetcher.fetch(url: url, timeout: timeout)
            } catch is CancellationError {
                return nil
            } catch {
                if Task.isCancelled { return nil }
                WispLog.debug(
                    .autoconfig,
                    "layer=autoconfig-xml probe=\(probe) domain=\(domain) reason=\(Self.sanitizedFailureReason(for: error))"
                )
                continue
            }

            if Task.isCancelled { return nil }

            guard let parsed = AutoconfigXMLParser.parse(data: data, email: email) else {
                WispLog.debug(.autoconfig, "layer=autoconfig-xml probe=\(probe) domain=\(domain) reason=parse-failed")
                continue
            }

            guard let imapHost = Self.validatedRemoteHost(parsed.imap.hostname),
                  Self.isValidPort(parsed.imap.port),
                  let smtpHost = Self.validatedRemoteHost(parsed.smtp.hostname),
                  Self.isValidPort(parsed.smtp.port) else {
                WispLog.warning(.autoconfig, "layer=autoconfig-xml probe=\(probe) domain=\(domain) reason=validation-rejected")
                continue
            }

            WispLog.info(.autoconfig, "source=autoconfig-xml probe=\(probe) domain=\(domain)")
            return DiscoveredMailConfig(
                imapHost: imapHost,
                imapPort: parsed.imap.port,
                imapSecurity: parsed.imap.security,
                smtpHost: smtpHost,
                smtpPort: parsed.smtp.port,
                smtpSecurity: parsed.smtp.security,
                username: parsed.username,
                appendToSent: true,
                preset: nil,
                source: .domainAutoconfig(domain: domain)
            )
        }

        return nil
    }

    private func discoverViaSRV(email: String, domain: String) async -> DiscoveredMailConfig? {
        guard let imap = await queryFirstValidSRV(name: "_imaps._tcp.\(domain)", security: .tls, domain: domain) else {
            return nil
        }

        if Task.isCancelled { return nil }

        let smtp: (host: String, port: Int, security: ConnectionSecurity)?
        if let submissions = await queryFirstValidSRV(name: "_submissions._tcp.\(domain)", security: .tls, domain: domain) {
            smtp = submissions
        } else if !Task.isCancelled {
            smtp = await queryFirstValidSRV(name: "_submission._tcp.\(domain)", security: .starttls, domain: domain)
        } else {
            smtp = nil
        }

        guard let smtp else {
            return nil
        }

        WispLog.info(.autoconfig, "source=dns-srv domain=\(domain)")
        return DiscoveredMailConfig(
            imapHost: imap.host,
            imapPort: imap.port,
            imapSecurity: imap.security,
            smtpHost: smtp.host,
            smtpPort: smtp.port,
            smtpSecurity: smtp.security,
            username: email,
            appendToSent: true,
            preset: nil,
            source: .dnsSRV(domain: domain)
        )
    }

    private func queryFirstValidSRV(
        name: String,
        security: ConnectionSecurity,
        domain: String
    ) async -> (host: String, port: Int, security: ConnectionSecurity)? {
        let records: [SRVRecord]
        do {
            records = try await dnsQuerier.querySRV(name: name, timeout: timeout)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            WispLog.debug(
                .autoconfig,
                "layer=dns-srv domain=\(domain) reason=\(Self.sanitizedFailureReason(for: error))"
            )
            return nil
        }

        if Task.isCancelled { return nil }

        let sorted = DNSRecordParser.selectSRV(from: records)
        guard !sorted.isEmpty else { return nil }

        for record in sorted {
            let port = Int(record.port)
            if let host = Self.validatedRemoteHost(record.target), Self.isValidPort(port) {
                return (host: host, port: port, security: security)
            }
        }

        WispLog.warning(.autoconfig, "layer=dns-srv domain=\(domain) reason=validation-rejected")
        return nil
    }

    private func discoverViaMX(email: String, domain: String) async -> DiscoveredMailConfig? {
        let records: [MXRecord]
        do {
            records = try await dnsQuerier.queryMX(domain: domain, timeout: timeout)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            WispLog.debug(
                .autoconfig,
                "layer=dns-mx domain=\(domain) reason=\(Self.sanitizedFailureReason(for: error))"
            )
            return nil
        }

        if Task.isCancelled { return nil }

        for record in DNSRecordParser.selectMX(from: records) {
            guard let exchange = Self.validatedRemoteHost(record.exchange) else {
                WispLog.warning(.autoconfig, "layer=dns-mx domain=\(domain) reason=validation-rejected")
                continue
            }
            if let preset = MailProviderPreset.match(mxHost: exchange) {
                WispLog.info(.autoconfig, "source=dns-mx provider=\(preset.id) domain=\(domain)")
                return preset.discoveredConfig(
                    email: email,
                    source: .dnsMXPreset(providerName: preset.displayName, domain: domain)
                )
            }
        }

        WispLog.debug(.autoconfig, "layer=dns-mx domain=\(domain) reason=no-match")
        return nil
    }

    public static func isValidPort(_ port: Int) -> Bool {
        (1...65535).contains(port)
    }

    /// Validates a remotely discovered host, rejecting empty, malformed, loopback, and link-local hosts.
    /// Remote XML/SRV/MX hostnames never allow loopback; only the hardcoded Proton Mail Bridge preset uses 127.0.0.1.
    public static func isValidRemoteHost(_ raw: String) -> Bool {
        validatedRemoteHost(raw) != nil
    }

    static func isAllowedRedirectURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              let host = url.host else {
            return false
        }
        return isValidRemoteHost(host)
    }

    public static func normalizeEmail(_ raw: String) -> (email: String, localPart: String, domain: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pieces = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard pieces.count == 2 else { return nil }

        let localPart = String(pieces[0])
        var domain = String(pieces[1])
        while domain.hasSuffix(".") {
            domain.removeLast()
        }
        guard !localPart.isEmpty, !domain.isEmpty else { return nil }
        return (email: "\(localPart)@\(domain)", localPart: localPart, domain: domain)
    }

    static func validatedRemoteHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == raw else { return nil }

        var host = trimmed.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
            guard let ipv6 = parseIPv6(host), !isDisallowedIPv6(ipv6) else {
                return nil
            }
            return host
        }

        if host == "." { return nil }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return nil }

        if host == "localhost" || host.hasSuffix(".localhost") {
            return nil
        }

        if let ipv6 = parseIPv6(host) {
            return isDisallowedIPv6(ipv6) ? nil : host
        }

        if let ipv4 = parseIPv4(host) {
            return isDisallowedIPv4(ipv4) ? nil : host
        }

        // Reject shorthand numeric IPv4 forms (for example "127.1" or "2130706433").
        var legacyAddr = in_addr()
        if host.withCString({ inet_aton($0, &legacyAddr) }) == 1 {
            return nil
        }

        guard host.count <= 253 else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }

        for label in labels {
            guard (1...63).contains(label.count),
                  label.first != "-",
                  label.last != "-" else {
                return nil
            }
            for byte in label.utf8 {
                let isLowerAlpha = byte >= 97 && byte <= 122
                let isDigit = byte >= 48 && byte <= 57
                let isHyphen = byte == 45
                if !(isLowerAlpha || isDigit || isHyphen) {
                    return nil
                }
            }
        }

        return host
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        var addr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func isDisallowedIPv4(_ hostOrder: UInt32) -> Bool {
        let firstOctet = (hostOrder >> 24) & 0xFF
        let secondOctet = (hostOrder >> 16) & 0xFF
        // Unspecified (0.0.0.0/8), loopback (127.0.0.0/8), link-local (169.254.0.0/16).
        if firstOctet == 0 || firstOctet == 127 {
            return true
        }
        if firstOctet == 169 && secondOctet == 254 {
            return true
        }
        return false
    }

    private static func parseIPv6(_ host: String) -> in6_addr? {
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return nil
        }
        return addr
    }

    private static func isDisallowedIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }

        // Unspecified (::) and loopback (::1).
        let isPrefixZero = bytes[0..<15].allSatisfy { $0 == 0 }
        if isPrefixZero && (bytes[15] == 0 || bytes[15] == 1) {
            return true
        }

        // Link-local (fe80::/10).
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 {
            return true
        }

        // IPv4-mapped IPv6 (::ffff:0:0/96).
        let isV4Mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isV4Mapped {
            let v4 = UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8 | UInt32(bytes[15])
            return isDisallowedIPv4(v4)
        }

        return false
    }

    private static func sanitizedFailureReason(for error: any Error) -> String {
        if let httpError = error as? AutoconfigHTTPError {
            switch httpError {
            case .nonHTTPS: return "non-https"
            case .invalidResponse: return "invalid-response"
            case .httpStatus(let code): return "http-\(code)"
            case .responseTooLarge: return "response-too-large"
            }
        }
        if let dnsError = error as? DNSQueryError {
            switch dnsError {
            case .invalidName: return "invalid-name"
            case .invalidTimeout: return "invalid-timeout"
            case .serviceError: return "dns-service-error"
            case .timedOut: return "timeout"
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "timeout"
            case .cannotFindHost, .dnsLookupFailed: return "dns-failed"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "tls-error"
            default:
                return "url-error"
            }
        }
        return "error"
    }
}
