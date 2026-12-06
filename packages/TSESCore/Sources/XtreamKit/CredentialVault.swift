import Foundation
import Security

/// Stores provider passwords in the Keychain. Nothing else in the app ever writes a password to disk.
public struct CredentialVault: Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "cloud.thesoftwareengineer.tse-s-iptv.credentials", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func query(_ account: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func setPassword(_ password: String, for profileID: UUID) throws {
        let account = profileID.uuidString
        let data = Data(password.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let s = SecItemAdd(add as CFDictionary, nil)
            guard s == errSecSuccess else { throw VaultError(status: s) }
        } else if status != errSecSuccess {
            throw VaultError(status: status)
        }
    }

    public func password(for profileID: UUID) -> String? {
        var q = query(profileID.uuidString)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func removePassword(for profileID: UUID) {
        SecItemDelete(query(profileID.uuidString) as CFDictionary)
    }

    public struct VaultError: Error, CustomStringConvertible {
        public let status: OSStatus
        public var description: String { "Keychain error \(status)" }
    }
}
