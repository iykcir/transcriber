import Foundation
import Security

public enum APIKeyError: LocalizedError, Equatable {
    case empty
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .empty: "Enter an API key."
        case .unavailable: "Secure storage is not available on this Mac."
        }
    }
}

public protocol APIKeyStoring: Sendable {
    func save(_ key: String) throws
    func remove() throws
    func get() -> String?
}

/// The Anthropic API key as a generic password in the user's Keychain.
/// `get()` never throws and never logs: any failure reads as "no key".
public struct KeychainAPIKeyStore: APIKeyStoring {
    private let service: String
    private let account: String

    public init(service: String = "com.transcriber.app", account: String = "anthropic-api-key") {
        self.service = service
        self.account = account
    }

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIKeyError.empty }
        let data = Data(trimmed.utf8)
        var status = SecItemUpdate(identity as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = identity
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw APIKeyError.unavailable }
    }

    public func remove() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIKeyError.unavailable
        }
    }

    public func get() -> String? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }
}
