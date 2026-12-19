import Foundation

public struct SMTPAccountConfig: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var security: ConnectionSecurity
    public var username: String
    public var password: String
    public var ehloDomain: String

    public init(
        host: String,
        port: Int = 465,
        security: ConnectionSecurity = .tls,
        username: String,
        password: String,
        ehloDomain: String = "wisp.local"
    ) {
        self.host = host
        self.port = port
        self.security = security
        self.username = username
        self.password = password
        self.ehloDomain = ehloDomain
    }

    public init(account: Account, password: String, ehloDomain: String = "wisp.local") {
        self.init(
            host: account.smtpHost,
            port: account.smtpPort,
            security: account.smtpSecurity,
            username: account.username,
            password: password,
            ehloDomain: ehloDomain
        )
    }
}

public enum SMTPError: Error, Sendable, Equatable, LocalizedError {
    case connectionFailed(String)
    case tlsUpgradeFailed(String)
    case authenticationFailed(String)
    case commandFailed(command: String, code: Int, message: String)
    case invalidResponse(String)
    case noRecipients
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason):
            return "SMTP connection failed: \(reason)"
        case .tlsUpgradeFailed(let reason):
            return "SMTP STARTTLS upgrade failed: \(reason)"
        case .authenticationFailed(let reason):
            return "SMTP authentication failed: \(reason)"
        case .commandFailed(let command, let code, let message):
            return "SMTP \(command) failed (\(code)): \(message)"
        case .invalidResponse(let reason):
            return "Invalid SMTP response: \(reason)"
        case .noRecipients:
            return "Cannot send message without recipients"
        case .disconnected:
            return "SMTP connection closed unexpectedly"
        }
    }
}

public protocol SMTPClient: Sendable {
    func send(_ message: OutgoingMIMEMessage) async throws
    func verifyConnection() async throws
}
