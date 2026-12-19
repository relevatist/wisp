import Foundation

public enum ConnectionSecurity: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case tls
    case starttls
}

public struct Account: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var displayName: String
    public var email: String
    public var imapHost: String
    public var imapPort: Int
    public var imapSecurity: ConnectionSecurity
    public var smtpHost: String
    public var smtpPort: Int
    public var smtpSecurity: ConnectionSecurity
    public var username: String
    public var appendToSent: Bool

    public init(
        id: UUID = UUID(),
        displayName: String,
        email: String,
        imapHost: String,
        imapPort: Int = 993,
        imapSecurity: ConnectionSecurity = .tls,
        smtpHost: String,
        smtpPort: Int = 465,
        smtpSecurity: ConnectionSecurity = .tls,
        username: String,
        appendToSent: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapSecurity = imapSecurity
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpSecurity = smtpSecurity
        self.username = username
        self.appendToSent = appendToSent
    }
}
