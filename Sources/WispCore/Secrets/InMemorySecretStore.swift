import Foundation

public actor InMemorySecretStore: SecretStore {
    private var storage: [UUID: String] = [:]

    public init() {}

    public func savePassword(_ password: String, forAccountId accountId: UUID) async throws {
        storage[accountId] = password
    }

    public func readPassword(forAccountId accountId: UUID) async throws -> String? {
        storage[accountId]
    }

    public func deletePassword(forAccountId accountId: UUID) async throws {
        storage.removeValue(forKey: accountId)
    }
}
