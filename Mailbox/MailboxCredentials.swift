import Foundation
import Security
import CryptoKit

enum MailboxCredentials {
    private static func query(_ mailboxID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "eecs.Maillbox.mailbox-access",
         kSecAttrAccount as String: mailboxID]
    }

    static func token(for mailboxID: String) throws -> String? {
        var request = query(mailboxID)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else { throw WorkerError.keychain }
        return token
    }

    static func save(_ token: String, for mailboxID: String) throws {
        let attributes = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query(mailboxID) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(mailboxID)
            item[kSecValueData as String] = Data(token.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw WorkerError.keychain }
        } else if status != errSecSuccess { throw WorkerError.keychain }
    }
    static func remove(for mailboxID: String) throws {
        let status = SecItemDelete(query(mailboxID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WorkerError.keychain }
    }

    /// Remove only the retired test credential, preserving any token from real pairing.
    static func removeRetiredTestCredential() throws -> Bool {
        guard let token = try token(for: "MB-B5B8") else { return false }
        let fingerprint = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        guard fingerprint == "232b7898b36be1fa4b02c366e4e4f2765e51f7d1f7ba367dcbbd001e369ba45b" else { return false }
        let status = SecItemDelete(query("MB-B5B8") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WorkerError.keychain }
        return true
    }

}
