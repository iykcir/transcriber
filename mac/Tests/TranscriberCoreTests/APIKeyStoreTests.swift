import Foundation
import Security
import Testing
@testable import TranscriberCore

// Ports test/api-key.test.js onto the Keychain. These touch the real login
// keychain, so each test uses its own throwaway service and removes it on
// every path. Never use the real service name here.

private func withStore(_ body: (KeychainAPIKeyStore, String) throws -> Void) throws {
    let service = "com.transcriber.app.test.\(UUID().uuidString)"
    let store = KeychainAPIKeyStore(service: service)
    defer { try? store.remove() }
    try body(store, service)
}

private func itemCount(service: String) -> Int {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecMatchLimit as String: kSecMatchLimitAll,
        kSecReturnAttributes as String: true,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return 0 }
    return (result as? [[String: Any]])?.count ?? 0
}

@Suite(.serialized) struct APIKeyStoreTests {
    @Test func saveTrimsTheKey() throws {
        try withStore { store, _ in
            try store.save("  sk-abc\n")
            #expect(store.get() == "sk-abc")
        }
    }

    @Test func saveRejectsABlankKey() throws {
        try withStore { store, _ in
            #expect(throws: APIKeyError.empty) { try store.save("   ") }
            #expect(store.get() == nil)
        }
    }

    @Test func removeClearsTheKey() throws {
        try withStore { store, _ in
            try store.save("sk-abc")
            try store.remove()
            #expect(store.get() == nil)
        }
    }

    @Test func removeWithNoKeyIsFine() throws {
        try withStore { store, _ in
            try store.remove()
            #expect(store.get() == nil)
        }
    }

    @Test func savingTwiceUpdatesInsteadOfDuplicating() throws {
        try withStore { store, service in
            try store.save("sk-one")
            try store.save("sk-two")
            #expect(store.get() == "sk-two")
            #expect(itemCount(service: service) == 1)
        }
    }

    @Test func errorMessagesMatchTheElectronApp() {
        #expect(APIKeyError.empty.errorDescription == "Enter an API key.")
        #expect(APIKeyError.unavailable.errorDescription == "Secure storage is not available on this Mac.")
    }
}
