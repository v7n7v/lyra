import Foundation
import Security
import LyraCore

// B1: API keys (AI providers, YouTube Data API, Last.fm) as generic-password Keychain items.
// Service com.glassdeck.studio.ai, account = AISecretAccount.account, readable after first unlock on this device
// only, never synchronized. Values are never logged, printed or placed in an error.

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String { "Keychain error (status \(status))" }
}

final class KeychainStore: AISecretStore, @unchecked Sendable {
    static let service = LyraPaths.isDevelopmentApp ? "com.glassdeck.studio.dev.ai" : "com.glassdeck.studio.ai"
    init() {}

    private func baseQuery(_ account: AISecretAccount) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account.account]
    }

    func secret(for account: AISecretAccount) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a key is saved, without reading it (no data is returned, so no access prompt).
    func hasSecret(for account: AISecretAccount) -> Bool {
        var query = baseQuery(account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// nil or an empty/whitespace string removes the item; anything else is trimmed and stored.
    func setSecret(_ value: String?, for account: AISecretAccount) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let query = baseQuery(account)
        if trimmed.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(trimmed.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw KeychainError(status: updateStatus) }

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            // The legacy file keychain can refuse the accessibility attribute; its items are device-local anyway.
            attributes.removeValue(forKey: kSecAttrAccessible as String)
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
