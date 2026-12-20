import Foundation
import Security

public struct KeychainSecretStore: SecretStore, Sendable {
    public static let defaultService = "com.relevatist.wisp.account"

    public let service: String

    public init(service: String = KeychainSecretStore.defaultService) {
        self.service = service
    }

    public func savePassword(_ password: String, forAccountId accountId: UUID) async throws {
        let data = Data(password.utf8)
        let query = baseQuery(forAccountId: accountId)

        var addQuery = query
        addQuery[kSecValueData as String] = data

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let attributes: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw SecretStoreError.keychainError(updateStatus)
            }
            return
        }

        throw SecretStoreError.keychainError(addStatus)
    }

    public func readPassword(forAccountId accountId: UUID) async throws -> String? {
        var query = baseQuery(forAccountId: accountId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainError(status)
        }
        guard let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidData
        }
        return password
    }

    public func deletePassword(forAccountId accountId: UUID) async throws {
        let query = baseQuery(forAccountId: accountId)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainError(status)
        }
    }

    private func baseQuery(forAccountId accountId: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountId.uuidString,
        ]
    }
}
