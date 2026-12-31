import Foundation
import LocalAuthentication
import Security

/// Keeps keys in the Keychain, for this iPhone only: never synced or backed up.
///
/// Each key is two items. The private key needs Face ID or the passcode to read
/// (`SecAccessControl` with user presence). Its public details sit in a second item
/// without that lock, so Stick can show which key is saved without asking for Face ID:
/// on a device, even the attributes of a locked item can need Face ID to read.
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

        var privateItem = query(account: name)
        privateItem[kSecAttrAccessControl as String] = access
        privateItem[kSecValueData as String] = key.rawPrivateKey
        try add(privateItem)

        var infoItem = query(account: infoAccount(name))
        infoItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        infoItem[kSecValueData as String] = try JSONEncoder().encode(StoredKeyInfo(key))
        try add(infoItem)
    }

    public func info(name: String) async throws -> StoredKeyInfo? {
        var request = query(account: infoAccount(name))
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeyStoreError.keychain(status)
        }
        guard let data = result as? Data else {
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
                var request = query(account: name)
                request[kSecReturnData as String] = true
                request[kSecMatchLimit as String] = kSecMatchLimitOne
                request[kSecUseAuthenticationContext as String] = context
                var result: CFTypeRef?
                let status = SecItemCopyMatching(request as CFDictionary, &result)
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
        for account in [name, infoAccount(name)] {
            let status = SecItemDelete(query(account: account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeyStoreError.keychain(status)
            }
        }
    }

    private func infoAccount(_ name: String) -> String {
        name + ".info"
    }

    private func add(_ item: [String: Any]) throws {
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeyStoreError.keychain(status)
        }
    }

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
