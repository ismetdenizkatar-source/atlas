import Foundation
#if canImport(Security)
import Security
#endif

/// Where the Claude API key lives. Never UserDefaults, files or logs.
public protocol SecretStore {
    func read() -> String?
    func write(_ value: String) throws
    func delete() throws
}

public final class MemorySecretStore: SecretStore {
    private var value: String?
    public init() {}
    public func read() -> String? { value }
    public func write(_ value: String) throws { self.value = value }
    public func delete() throws { value = nil }
}

#if canImport(Security)
public struct KeychainError: Error, Equatable { public let status: OSStatus }

public struct KeychainSecretStore: SecretStore {
    public static let service = "com.bruperlabs.atlas"
    public static let account = "anthropic-api-key"

    private let account: String

    public init(account: String = KeychainSecretStore.account) { self.account = account }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ value: String) throws {
        let data = Data(value.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
#endif
