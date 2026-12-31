import StickCore
import Testing
@testable import Stick

/// A throwaway ed25519 key made with ssh-keygen for these tests. It opens nothing.
private let testKeyText = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDSiktlbB3hTKLBA8YIv1nsamZcT2NQD/4q1xvhyp5MmwAAAJi+9/O5vvfz
uQAAAAtzc2gtZWQyNTUxOQAAACDSiktlbB3hTKLBA8YIv1nsamZcT2NQD/4q1xvhyp5Mmw
AAAED5yuJ1M/sf66DGaJUsDrcQb+q1E3fyuZJRtYAdvXvXhtKKS2VsHeFMosEDxgi/Wexq
ZlxPY1AP/irXG+HKnkybAAAAEHRlc3R1c2VyQGV4YW1wbGUBAgMEBQ==
-----END OPENSSH PRIVATE KEY-----
"""

@MainActor
@Suite("App model")
struct AppModelTests {
    @Test("Saving a key shows its details, locked")
    func saveShowsDetails() async throws {
        let model = AppModel(store: InMemoryKeyStore())
        let key = try KeyImporter.importKey(from: testKeyText)
        try await model.save(key)
        #expect(model.keyInfo?.fingerprint == key.file.fingerprint)
        #expect(!model.isUnlocked)
    }

    @Test("Unlocking asks once and then stays unlocked")
    func unlockAsksOnce() async throws {
        let store = InMemoryKeyStore()
        let model = AppModel(store: store)
        try await model.save(KeyImporter.importKey(from: testKeyText))
        try await model.unlock()
        try await model.unlock()
        let asks = await store.unlockCount
        #expect(model.isUnlocked)
        #expect(asks == 1)
    }

    @Test("Deleting the key clears it and locks the vault")
    func deleteClears() async throws {
        let model = AppModel(store: InMemoryKeyStore())
        try await model.save(KeyImporter.importKey(from: testKeyText))
        try await model.unlock()
        try await model.deleteKey()
        #expect(model.keyInfo == nil)
        #expect(!model.isUnlocked)
    }
}
