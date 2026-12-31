import Foundation
import StickCore
import Testing

/// Reads a file from Fixtures/Keys, the throwaway keys made with ssh-keygen.
private func keyFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// The fingerprint `ssh-keygen -l` printed for a fixture when it was made.
private func expectedFingerprint(_ name: String) throws -> String? {
    for line in try keyFixture("fingerprints.txt").split(separator: "\n") {
        let parts = line.split(separator: " ")
        if parts.count == 2, parts[0] == name {
            return String(parts[1])
        }
    }
    return nil
}

/// The public half of a fixture key, standing in for a server's host key.
private func publicKey(_ name: String) throws -> SSHPublicKey {
    let file = try OpenSSHKeyFile(text: keyFixture(name))
    return try #require(SSHPublicKey(line: file.publicKeyLine))
}

/// A store whose file sits in a new temporary folder, so tests never share a file.
private func makeStore() -> (store: HostKeyStore, fileURL: URL) {
    let fileURL = URL.temporaryDirectory
        .appending(path: "HostKeyTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json")
    return (HostKeyStore(fileURL: fileURL), fileURL)
}

private let host = "cluster.example.edu"

/// 31 December 2026 at midnight UTC: whole seconds, as the file saves dates.
private let pinDate = Date(timeIntervalSince1970: 1_798_675_200)

@Suite("Public key lines")
struct SSHPublicKeyTests {
    @Test("A .pub line reads, with ssh-keygen's fingerprint")
    func readsPubLine() throws {
        let key = try #require(SSHPublicKey(line: keyFixture("test_ed25519.pub")))
        let expected = try expectedFingerprint("test_ed25519")
        let file = try OpenSSHKeyFile(text: keyFixture("test_ed25519"))
        #expect(key.keyType == "ssh-ed25519")
        #expect(key.fingerprint == expected)
        #expect(key.line == file.publicKeyLine)
    }

    @Test("Fingerprints match ssh-keygen for RSA keys too")
    func rsaFingerprint() throws {
        let key = try publicKey("test_rsa")
        let expected = try expectedFingerprint("test_rsa")
        #expect(key.keyType == "ssh-rsa")
        #expect(key.fingerprint == expected)
    }

    @Test("Windows line endings, tabs, extra spaces and a missing comment still read")
    func untidyLines() throws {
        let text = try keyFixture("test_ed25519.pub")
        let key = try #require(SSHPublicKey(line: text))
        let variants = [
            text.replacingOccurrences(of: "\n", with: "\r\n"),
            "  " + text.replacingOccurrences(of: " ", with: "\t") + "  ",
            key.line,
        ]
        for variant in variants {
            #expect(SSHPublicKey(line: variant) == key)
        }
    }

    @Test("Text that is not a public key is refused")
    func notAKey() throws {
        let key = try publicKey("test_ed25519")
        let typeOnly = key.blob.prefix(4 + "ssh-ed25519".utf8.count)
        let refused = [
            "",
            "hello",
            "ssh-ed25519 not-base64",
            "ssh-rsa " + key.blob.base64EncodedString(), // stated type differs from the key's
            "ssh-ed25519 " + typeOnly.base64EncodedString(), // the type without the key
        ]
        for text in refused {
            #expect(SSHPublicKey(line: text) == nil)
        }
    }
}

@Suite("Host key pinning")
struct HostKeyStoreTests {
    @Test("The first connection to a host reports the key it showed")
    func firstConnection() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        await #expect(throws: HostKeyError.firstConnection(host: host, port: 22, presented: key)) {
            try await store.verify(key, host: host, port: 22)
        }
    }

    @Test("A pinned key is trusted on later connections")
    func pinnedKeyTrusted() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        try await store.pin(key, host: host, port: 22, at: pinDate)
        try await store.verify(key, host: host, port: 22)
        let pinned = try await store.pinnedKey(host: host, port: 22)
        #expect(pinned?.key == key)
        #expect(pinned?.pinnedAt == pinDate)
    }

    @Test("A changed key is refused, even one of another type")
    func changedKeyRefused() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        try await store.pin(key, host: host, port: 22, at: pinDate)
        let found = try await store.pinnedKey(host: host, port: 22)
        let pinned = try #require(found)
        let others = try [publicKey("test_ed25519_passphrase"), publicKey("test_rsa")]
        for other in others {
            await #expect(throws: HostKeyError.changedKey(pinned: pinned, presented: other)) {
                try await store.verify(other, host: host, port: 22)
            }
        }
    }

    @Test("Pinned keys are saved in the file and survive a restart")
    func survivesRestart() async throws {
        let (store, fileURL) = makeStore()
        let key = try publicKey("test_ed25519")
        try await store.pin(key, host: host, port: 22, at: pinDate)
        let restarted = HostKeyStore(fileURL: fileURL)
        try await restarted.verify(key, host: host, port: 22)
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(text.contains(key.line))
        #expect(text.contains("2026-12-31T00:00:00Z"))
    }

    @Test("Ports tell hosts apart, and names ignore case and a trailing dot")
    func hostMatching() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        try await store.pin(key, host: "Cluster.EXAMPLE.edu.", port: 22, at: pinDate)
        try await store.verify(key, host: host, port: 22)
        await #expect(throws: HostKeyError.firstConnection(host: host, port: 2222, presented: key)) {
            try await store.verify(key, host: host, port: 2222)
        }
    }

    @Test("Pinning again replaces the old key")
    func pinReplaces() async throws {
        let (store, _) = makeStore()
        let oldKey = try publicKey("test_ed25519")
        let newKey = try publicKey("test_ed25519_passphrase")
        try await store.pin(oldKey, host: host, port: 22, at: pinDate)
        try await store.pin(newKey, host: host, port: 22, at: pinDate)
        try await store.verify(newKey, host: host, port: 22)
        let pinned = try await store.pinnedKey(host: host, port: 22)
        #expect(pinned?.key == newKey)
    }

    @Test("Forgetting a host makes its next connection a first one, and leaves other hosts alone")
    func forgetHost() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        try await store.pin(key, host: host, port: 22, at: pinDate)
        try await store.pin(key, host: "other.example.edu", port: 22, at: pinDate)
        try await store.forget(host: host, port: 22)
        await #expect(throws: HostKeyError.firstConnection(host: host, port: 22, presented: key)) {
            try await store.verify(key, host: host, port: 22)
        }
        try await store.verify(key, host: "other.example.edu", port: 22)
    }

    @Test("A damaged file is reported and left alone until all keys are forgotten")
    func damagedFile() async throws {
        let (store, fileURL) = makeStore()
        let key = try publicKey("test_ed25519")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("not json".utf8).write(to: fileURL)
        await #expect(throws: HostKeyError.unreadableStore) {
            try await store.verify(key, host: host, port: 22)
        }
        await #expect(throws: HostKeyError.unreadableStore) {
            try await store.pin(key, host: host, port: 22, at: pinDate)
        }
        let untouched = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(untouched == "not json")
        try await store.forgetAll()
        await #expect(throws: HostKeyError.firstConnection(host: host, port: 22, presented: key)) {
            try await store.verify(key, host: host, port: 22)
        }
    }

    @Test("Each error message is one paragraph of whole sentences, naming the host")
    func messages() async throws {
        let (store, _) = makeStore()
        let key = try publicKey("test_ed25519")
        let rsaKey = try publicKey("test_rsa")
        try await store.pin(key, host: host, port: 22, at: pinDate)
        let found = try await store.pinnedKey(host: host, port: 22)
        let pinned = try #require(found)
        let errors: [HostKeyError] = [
            .firstConnection(host: host, port: 22, presented: key),
            .changedKey(pinned: pinned, presented: rsaKey),
            .unreadableStore,
        ]
        for error in errors {
            #expect(!error.message.contains("\n"))
            #expect(!error.message.contains("  "))
            #expect(error.message.hasSuffix("."))
        }
        #expect(errors[0].message.contains(host))
        #expect(errors[1].message.hasPrefix(host))
    }
}
