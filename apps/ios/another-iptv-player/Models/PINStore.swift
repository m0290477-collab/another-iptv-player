import CryptoKit
import Foundation
import Security

/// Round 15 (C3): the parental PIN, stored ONLY in the Keychain —
/// never in UserDefaults, never in the database, never exported by
/// either backup flow. The PIN guards three things (C5): turning OFF
/// the adult-content filter, confirming Delete Account, and — when
/// the separate "Lock settings with PIN" toggle is on — opening
/// either Settings screen. It also stands behind the locked
/// (adult-filtered) categories in spirit: the filter itself stays
/// the existing per-playlist `filterAdultContent` flag; the PIN is
/// what prevents casually switching that filter off.
enum PINStore {
    private static let service = "com.irqus.superx.parental-pin"
    private static let account = "pin"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static var hasPIN: Bool {
        var query = baseQuery
        query[kSecReturnData as String] = false
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// The stored payload, read only for verification — never
    /// displayed anywhere and never written to a log.
    ///
    /// Build 95 (security): current payloads are
    /// "v1$<base64 salt>$<base64 SHA-256(salt‖PIN)>" — the same
    /// salted-hash form AppLockService uses — never the PIN itself.
    /// A payload without the v1 structure is a legacy plaintext PIN
    /// stored by an earlier build; `verify` accepts it once and
    /// immediately re-stores it hashed (see below), so existing
    /// PINs keep working and the plaintext copy disappears.
    private static func storedValue() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    private static func hash(pin: String, salt: Data) -> Data {
        var data = salt
        data.append(Data(pin.utf8))
        return Data(SHA256.hash(data: data))
    }

    static func verify(_ candidate: String) -> Bool {
        guard let stored = storedValue(), !stored.isEmpty else { return false }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = stored.split(separator: "$", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "v1",
           let salt = Data(base64Encoded: String(parts[1])),
           let expected = Data(base64Encoded: String(parts[2])) {
            return hash(pin: trimmed, salt: salt) == expected
        }
        // Legacy plaintext payload. (Constant-shape comparison is
        // unnecessary here — a local UI gate, not a network
        // verifier.) On the one correct entry, upgrade the stored
        // value to the hashed form.
        guard stored == trimmed else { return false }
        setPIN(trimmed)
        return true
    }

    @discardableResult
    static func setPIN(_ pin: String) -> Bool {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, 16, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { return false }
        let payload = "v1$\(salt.base64EncodedString())$\(hash(pin: trimmed, salt: salt).base64EncodedString())"
        guard let data = payload.data(using: .utf8) else { return false }
        // Replace any existing item (set == change).
        SecItemDelete(baseQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func clearPIN() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
