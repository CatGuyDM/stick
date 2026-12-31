import CryptoKit
import Foundation
import StickCore
import Testing

/// Reads a file from Fixtures/Keys. Those keys were made with ssh-keygen for these
/// tests only and open nothing.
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

@Suite("Key import")
struct KeyImporterTests {
    @Test("A plain ed25519 key imports, with ssh-keygen's fingerprint")
    func plainKey() throws {
        let key = try KeyImporter.importKey(from: keyFixture("test_ed25519"))
        let expected = try expectedFingerprint("test_ed25519")
        #expect(key.file.keyType == "ssh-ed25519")
        #expect(!key.file.isEncrypted)
        #expect(key.file.fingerprint == expected)
        #expect(key.rawPrivateKey.count == 32)
    }

    @Test("The public key line matches the .pub file")
    func publicKeyLine() throws {
        let key = try KeyImporter.importKey(from: keyFixture("test_ed25519"))
        let pubFile = try keyFixture("test_ed25519.pub")
        let expected = pubFile.split(separator: " ").prefix(2).joined(separator: " ")
        #expect(key.file.publicKeyLine == expected)
    }

    @Test("Windows line endings, stray spaces and joined lines still import")
    func untidyText() throws {
        let text = try keyFixture("test_ed25519")
        let expected = try expectedFingerprint("test_ed25519")
        let variants = [
            text.replacingOccurrences(of: "\n", with: "\r\n"),
            "  \n\n" + text + "\n\n  ",
            text.split(separator: "\n").joined(separator: " "),
        ]
        for variant in variants {
            let key = try KeyImporter.importKey(from: variant)
            #expect(key.file.fingerprint == expected)
        }
    }

    @Test("A key with a passphrase asks for it, refuses a wrong one and opens with the right one")
    func passphraseKey() throws {
        let text = try keyFixture("test_ed25519_passphrase")
        let expected = try expectedFingerprint("test_ed25519_passphrase")
        #expect(throws: KeyImportError.passphraseRequired) {
            try KeyImporter.importKey(from: text)
        }
        #expect(throws: KeyImportError.wrongPassphrase) {
            try KeyImporter.importKey(from: text, passphrase: "wrong passphrase")
        }
        let key = try KeyImporter.importKey(from: text, passphrase: "correct horse battery staple")
        #expect(key.file.isEncrypted)
        #expect(key.file.fingerprint == expected)
    }

    @Test("An RSA key is refused, with its type named")
    func rsaKey() throws {
        let text = try keyFixture("test_rsa")
        #expect(throws: KeyImportError.unsupportedKeyType("ssh-rsa")) {
            try KeyImporter.importKey(from: text)
        }
    }

    @Test("Fingerprints match ssh-keygen for other key types too")
    func rsaFingerprint() throws {
        let file = try OpenSSHKeyFile(text: keyFixture("test_rsa"))
        let expected = try expectedFingerprint("test_rsa")
        #expect(file.fingerprint == expected)
    }

    @Test("Choosing the .pub file explains the mix-up")
    func publicKeyFile() throws {
        let text = try keyFixture("test_ed25519.pub")
        #expect(throws: KeyImportError.publicKeyInstead) {
            try KeyImporter.importKey(from: text)
        }
    }

    @Test("Text that is not a key is refused")
    func notAKey() {
        #expect(throws: KeyImportError.notAnOpenSSHKey) {
            try KeyImporter.importKey(from: "hello")
        }
        #expect(throws: KeyImportError.notAnOpenSSHKey) {
            try KeyImporter.importKey(from: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n")
        }
    }

    @Test("A key cut short is refused")
    func cutShort() throws {
        let lines = try keyFixture("test_ed25519").split(separator: "\n")
        let cut = (lines.prefix(3) + [lines[lines.count - 1]]).joined(separator: "\n")
        #expect(throws: KeyImportError.self) {
            try KeyImporter.importKey(from: cut)
        }
    }

    @Test("A key whose private part is damaged is refused")
    func damagedPrivatePart() throws {
        let text = try keyFixture("test_ed25519")
        let body = text.split(separator: "\n").dropFirst().dropLast().joined()
        var raw = try #require(Data(base64Encoded: body))
        raw[98] ^= 0xFF // the first of the two check numbers that open the private part
        let broken = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + raw.base64EncodedString() + "\n-----END OPENSSH PRIVATE KEY-----\n"
        #expect(throws: KeyImportError.damaged) {
            try KeyImporter.importKey(from: broken)
        }
    }

    @Test("The imported key signs, and its public key checks the signature")
    func signingKey() throws {
        let key = try KeyImporter.importKey(from: keyFixture("test_ed25519"))
        let signingKey = try key.signingKey()
        let message = Data("hostname".utf8)
        let signature = try signingKey.signature(for: message)
        #expect(signingKey.rawRepresentation == key.rawPrivateKey)
        #expect(signingKey.publicKey.isValidSignature(signature, for: message))
    }
}
