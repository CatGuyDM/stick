import Foundation
import StickCore
import Testing

/// The plain test key from Fixtures/Keys, imported.
private func importedTestKey() throws -> ImportedKey {
    let url = try #require(Bundle.module.url(forResource: "test_ed25519", withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try KeyImporter.importKey(from: String(contentsOf: url, encoding: .utf8))
}

/// A vault over an in-memory store that holds the test key.
private func makeVault(unlockDelay: Duration = .zero) async throws -> (KeyVault, InMemoryKeyStore) {
    let store = InMemoryKeyStore(unlockDelay: unlockDelay)
    try await store.save(importedTestKey(), name: KeyVault.defaultName)
    return (KeyVault(store: store), store)
}

@Suite("Key storage")
struct KeyStorageTests {
    @Test("The in-memory store saves, reads back and deletes a key")
    func inMemoryRoundTrip() async throws {
        let store = InMemoryKeyStore()
        let key = try importedTestKey()
        let before = try await store.info(name: "default")
        #expect(before == nil)
        try await store.save(key, name: "default")
        let info = try await store.info(name: "default")
        #expect(info == StoredKeyInfo(key))
        let privateKey = try await store.privateKey(name: "default", reason: "test")
        #expect(privateKey == key.rawPrivateKey)
        try await store.delete(name: "default")
        let after = try await store.info(name: "default")
        #expect(after == nil)
        await #expect(throws: KeyStoreError.noKey) {
            try await store.privateKey(name: "default", reason: "test")
        }
    }

    @Test("The vault asks once, then serves the key from memory")
    func asksOnce() async throws {
        let (vault, store) = try await makeVault()
        _ = try await vault.privateKey(reason: "test")
        _ = try await vault.privateKey(reason: "test")
        let asks = await store.unlockCount
        #expect(asks == 1)
    }

    @Test("Four minutes away keeps the key unlocked")
    func shortTimeAway() async throws {
        let (vault, store) = try await makeVault()
        _ = try await vault.privateKey(reason: "test")
        let start = ContinuousClock.now
        await vault.wentAway(at: start)
        await vault.cameBack(at: start.advanced(by: .seconds(4 * 60)))
        _ = try await vault.privateKey(reason: "test")
        let asks = await store.unlockCount
        #expect(asks == 1)
    }

    @Test("More than five minutes away forgets the key, so the next use asks again")
    func longTimeAway() async throws {
        let (vault, store) = try await makeVault()
        _ = try await vault.privateKey(reason: "test")
        let start = ContinuousClock.now
        await vault.wentAway(at: start)
        await vault.cameBack(at: start.advanced(by: .seconds(5 * 60 + 1)))
        let unlocked = await vault.isUnlocked
        #expect(!unlocked)
        _ = try await vault.privateKey(reason: "test")
        let asks = await store.unlockCount
        #expect(asks == 2)
    }

    @Test("Two connections at once ask only once")
    func concurrentUse() async throws {
        let (vault, store) = try await makeVault(unlockDelay: .milliseconds(50))
        async let first = vault.privateKey(reason: "test")
        async let second = vault.privateKey(reason: "test")
        let keys = try await [first, second]
        #expect(keys[0] == keys[1])
        let asks = await store.unlockCount
        #expect(asks == 1)
    }

    @Test("A cancelled Face ID leaves the key locked, and the next use asks again")
    func cancelledUnlock() async throws {
        let (vault, store) = try await makeVault()
        await store.cancelNextUnlock()
        await #expect(throws: KeyStoreError.cancelled) {
            try await vault.privateKey(reason: "test")
        }
        let unlocked = await vault.isUnlocked
        #expect(!unlocked)
        _ = try await vault.privateKey(reason: "test")
        let asks = await store.unlockCount
        #expect(asks == 2)
    }

    @Test("lock() forgets the key at once")
    func lockForgets() async throws {
        let (vault, store) = try await makeVault()
        _ = try await vault.privateKey(reason: "test")
        await vault.lock()
        _ = try await vault.privateKey(reason: "test")
        let asks = await store.unlockCount
        #expect(asks == 2)
    }
}
