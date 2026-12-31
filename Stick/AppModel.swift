import Foundation
import Observation
import StickCore

/// What the screens share: the saved key's public details and the vault that unlocks it.
@Observable
final class AppModel {
    /// The words iOS shows when it asks for Face ID or the passcode.
    static let unlockReason = "Unlock your SSH key"

    let store: any KeyStore
    let vault: KeyVault

    /// The saved key's public details, or `nil` before a key is imported.
    private(set) var keyInfo: StoredKeyInfo?

    /// Whether the key is unlocked, so connecting won't ask for Face ID.
    private(set) var isUnlocked = false

    init(store: any KeyStore = KeychainKeyStore()) {
        self.store = store
        vault = KeyVault(store: store)
    }

    /// Reads the saved key's details again, without Face ID.
    func refresh() async {
        keyInfo = try? await store.info(name: KeyVault.defaultName)
        isUnlocked = await vault.isUnlocked
    }

    /// Saves an imported key in place of the one before, and locks the vault.
    func save(_ key: ImportedKey) async throws {
        try await store.save(key, name: KeyVault.defaultName)
        await vault.lock()
        await refresh()
    }

    /// Deletes the saved key.
    func deleteKey() async throws {
        try await store.delete(name: KeyVault.defaultName)
        await vault.lock()
        await refresh()
    }

    /// Unlocks the key with Face ID or the passcode, unless it is already unlocked.
    func unlock() async throws {
        _ = try await vault.privateKey(reason: Self.unlockReason)
        await refresh()
    }

    /// Call when Stick goes to the background.
    func wentAway() async {
        await vault.wentAway()
    }

    /// Call when Stick comes back. After more than five minutes away, the key is locked again.
    func cameBack() async {
        await vault.cameBack()
        await refresh()
    }
}
