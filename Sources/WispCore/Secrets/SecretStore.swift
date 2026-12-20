import Foundation
import Security

public enum SecretStoreError: Error, LocalizedError, Sendable, Equatable {
    case keychainError(OSStatus)
    case invalidData

    public var errorDescription: String? {
        switch self {
        case .keychainError(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))"
        case .invalidData:
            return "Stored keychain item could not be decoded as UTF-8."
        }
    }
}

public protocol SecretStore: Sendable {
    func savePassword(_ password: String, forAccountId accountId: UUID) async throws
    func readPassword(forAccountId accountId: UUID) async throws -> String?
    func deletePassword(forAccountId accountId: UUID) async throws
}
