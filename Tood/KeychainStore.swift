import Foundation
import Security

/// Minimal Keychain wrapper for the Google refresh token — the one truly
/// sensitive value this app stores, so it never touches disk in plaintext
/// the way UserDefaults would.
enum KeychainStore {
    private static let service = "com.renee.Today"

    /// Update-in-place first, add if missing — never delete-then-add, which
    /// could destroy the existing value if the add half failed (locked
    /// keychain, ACL denial). Returns whether the value is actually stored,
    /// so callers don't report "connected" on a write that went nowhere.
    @discardableResult
    static func write(key: String, value: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let update: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return true }

        if updateStatus == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = Data(value.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            if addStatus == errSecSuccess { return true }
            NSLog("Tood: keychain add failed for %@ (OSStatus %d)", key, addStatus)
            return false
        }

        NSLog("Tood: keychain update failed for %@ (OSStatus %d)", key, updateStatus)
        return false
    }

    static func read(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
