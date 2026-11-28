import Foundation
import Security

/// Playlist logins at rest (the Android app uses the Keystore for the same job).
enum Keychain {
    static let service = "net.codylab.housetv.provider"

    static func set(_ data: Data, for account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let rc = SecItemAdd(add as CFDictionary, nil)
        if rc != errSecSuccess { NSLog("HouseTV: keychain save failed (%d)", rc) }
        return rc == errSecSuccess
    }

    static func get(_ account: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let rc = SecItemCopyMatching(q as CFDictionary, &out)
        if rc != errSecSuccess, rc != errSecItemNotFound { NSLog("HouseTV: keychain read failed (%d)", rc) }
        return out as? Data
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
