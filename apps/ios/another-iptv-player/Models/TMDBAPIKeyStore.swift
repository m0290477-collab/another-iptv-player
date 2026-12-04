import Foundation
import Security

/// Build 96 (TMDB-ready): the owner's TMDB API key, stored ONLY in
/// the Keychain — never in UserDefaults, never in the database,
/// never exported by either backup flow, never synced (no
/// `kSecAttrSynchronizable`, so it never rides iCloud Keychain).
/// This mirrors `PINStore` exactly in shape: a dedicated caseless
/// enum, its own service + account, delete-then-add writes, and
/// device-only accessibility.
///
/// Two deliberate differences from `PINStore`:
///   - The payload is the key itself as plain UTF-8, NOT the `v1$`
///     salted hash: a PIN only ever needs verification, but an API
///     key must be read back verbatim to send to TMDB (the same
///     reason `CredentialStore` stores playlist passwords
///     recoverably).
///   - There is NO settings UI for it in this build. The key is
///     plumbing for the day the owner supplies a free TMDB
///     Developer key; until a key exists, `TMDBClient` is dormant
///     (see TMDBClient.swift).
///
/// Default state: no Keychain item exists, `apiKey` is nil, and
/// the whole TMDB layer is inert.
enum TMDBAPIKeyStore {
    private static let service = "com.irqus.superx.tmdb"
    private static let account = "api-key"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static var hasKey: Bool {
        var query = baseQuery
        query[kSecReturnData as String] = false
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// The stored key, trimmed; nil when no key is stored or the
    /// stored value is empty/whitespace. Read only to build TMDB
    /// requests — never displayed anywhere and never written to a
    /// log.
    static var apiKey: String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    static func setAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let data = trimmed.data(using: .utf8) else { return false }
        // Replace any existing item (set == change).
        SecItemDelete(baseQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func clearAPIKey() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
