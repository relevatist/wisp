import Foundation
import Testing
@testable import WispCore

@Suite("SecretStore")
struct SecretStoreTests {
    @Test
    func inMemorySecretStoreCrud() async throws {
        let store = InMemorySecretStore()
        let accountId = UUID()

        #expect(try await store.readPassword(forAccountId: accountId) == nil)

        try await store.savePassword("initial-secret", forAccountId: accountId)
        #expect(try await store.readPassword(forAccountId: accountId) == "initial-secret")

        try await store.savePassword("updated-secret", forAccountId: accountId)
        #expect(try await store.readPassword(forAccountId: accountId) == "updated-secret")

        try await store.deletePassword(forAccountId: accountId)
        #expect(try await store.readPassword(forAccountId: accountId) == nil)

        // Deleting a missing entry succeeds without error.
        try await store.deletePassword(forAccountId: accountId)
    }

    @Test
    func keychainSecretStoreCrud() async throws {
        let service = "com.relevatist.wisp.tests.\(UUID().uuidString)"
        let store = KeychainSecretStore(service: service)
        let accountId = UUID()

        do {
            #expect(try await store.readPassword(forAccountId: accountId) == nil)

            try await store.savePassword("first-password", forAccountId: accountId)
            #expect(try await store.readPassword(forAccountId: accountId) == "first-password")

            try await store.savePassword("rotated-password", forAccountId: accountId)
            #expect(try await store.readPassword(forAccountId: accountId) == "rotated-password")

            try await store.deletePassword(forAccountId: accountId)
            #expect(try await store.readPassword(forAccountId: accountId) == nil)

            // Deleting a missing entry succeeds without error.
            try await store.deletePassword(forAccountId: accountId)
        } catch {
            try? await store.deletePassword(forAccountId: accountId)
            throw error
        }
    }
}
