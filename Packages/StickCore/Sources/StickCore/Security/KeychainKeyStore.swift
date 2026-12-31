import Foundation
import LocalAuthentication
import Security

/// Keeps keys in the Keychain as items for this iPhone only, which need Face ID or the
/// passcode to read (`SecAccessControl` with user presence). They are never synced or
/// backed up. The public details sit in the item's attributes, readable without Face ID.
public struct KeychainKeyStore: KeyStore {
    /// The Keychain service the items are filed under.
    public let service: String

    public init(service: String = "Stick SSH keys") {
        self.service = service
    }

    public func save(_ key: ImportedKey, name: String) async throws {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil
        ) else {
            throw KeyStoreError.keychain(errSecParam)
        }
        try await delete(name: name)
        var item = baseQuery(name: name)
        item[kSecAttrGeneric as String] = try JSONEncoder().encode(StoredKeyInfo(key))
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = key.rawPrivateKey
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeyStoreError.keychain(status)
        }
    }

    public func info(name: String) async throws -> StoredKeyInfo? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = baseQuery(name: name)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeyStoreError.keychain(status)
        }
        guard let attributes = result as? [String: Any],
              let data = attributes[kSecAttrGeneric as String] as? Data
        else {
            throw KeyStoreError.unreadable
        }
        return try JSONDecoder().decode(StoredKeyInfo.self, from: data)
    }

    public func privateKey(name: String, reason: String) async throws -> Data {
        // Reading the item shows Face ID and waits for it, so it runs off the main thread.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let context = LAContext()
                context.localizedReason = reason
                var query = baseQuery(name: name)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                query[kSecUseAuthenticationContext as String] = context
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                switch status {
                case errSecSuccess:
                    if let data = result as? Data {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: KeyStoreError.unreadable)
                    }
                case errSecItemNotFound:
                    continuation.resume(throwing: KeyStoreError.noKey)
                case errSecUserCanceled:
                    continuation.resume(throwing: KeyStoreError.cancelled)
                default:
                    continuation.resume(throwing: KeyStoreError.keychain(status))
                }
            }
        }
    }

    public func delete(name: String) async throws {
        let status = SecItemDelete(baseQuery(name: name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.keychain(status)
        }
    }

    private func baseQuery(name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
