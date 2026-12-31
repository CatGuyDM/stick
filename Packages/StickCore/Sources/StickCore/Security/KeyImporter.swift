import Citadel
import CryptoKit
import Foundation

/// Why a key file could not be imported. `message` explains it for the import screen.
public enum KeyImportError: Error, Equatable, Sendable {
    /// The file is the public half of the key pair.
    case publicKeyInstead
    /// The text is not a complete OpenSSH private key.
    case notAnOpenSSHKey
    /// The file holds more than one key.
    case multipleKeys
    /// A key type Stick does not import, such as `ssh-rsa`.
    case unsupportedKeyType(String)
    /// A passphrase cipher the SSH library cannot open.
    case unsupportedCipher(String)
    /// The key has a passphrase and none was given.
    case passphraseRequired
    /// The passphrase does not open the key.
    case wrongPassphrase
    /// The header reads correctly, but the private key inside does not.
    case damaged

    /// One or two sentences for the import screen.
    public var message: String {
        switch self {
        case .publicKeyInstead:
            "This is the public key. Choose the file with the same name but without .pub."
        case .notAnOpenSSHKey:
            "This isn’t an OpenSSH private key, or the file is incomplete."
        case .multipleKeys:
            "This file holds more than one key. Choose a file with a single key."
        case .unsupportedKeyType(let keyType):
            "Stick imports ed25519 keys, and this one is \(keyType)."
        case .unsupportedCipher(let cipher):
            "This key’s passphrase uses \(cipher), which Stick can’t open."
        case .passphraseRequired:
            "This key has a passphrase. Enter it to import the key."
        case .wrongPassphrase:
            "That passphrase doesn’t open this key."
        case .damaged:
            "The key file is damaged. Copy it again from the cluster."
        }
    }
}

/// An ed25519 private key read from an OpenSSH key file.
public struct ImportedKey: Sendable, Equatable {
    /// The file's header: key type, fingerprint and public key.
    public let file: OpenSSHKeyFile

    /// The 32-byte private key, the form the Keychain will store.
    public let rawPrivateKey: Data

    /// The private key as the type the SSH library signs with.
    public func signingKey() throws -> Curve25519.Signing.PrivateKey {
        try Curve25519.Signing.PrivateKey(rawRepresentation: rawPrivateKey)
    }
}

/// Reads OpenSSH private key files for import.
public enum KeyImporter {
    /// The passphrase ciphers the SSH library can open.
    static let supportedCiphers: Set<String> = ["none", "aes128-ctr", "aes256-ctr"]

    /// Reads an ed25519 key from the text of an OpenSSH private key file.
    ///
    /// - Parameters:
    ///   - text: the whole key file, as read from Files.
    ///   - passphrase: the key's passphrase, if it has one.
    /// - Throws: a `KeyImportError`, whose `message` explains the problem.
    public static func importKey(from text: String, passphrase: String? = nil) throws -> ImportedKey {
        let file = try OpenSSHKeyFile(text: text)
        guard file.keyType == "ssh-ed25519" else {
            throw KeyImportError.unsupportedKeyType(file.keyType)
        }
        guard supportedCiphers.contains(file.cipherName) else {
            throw KeyImportError.unsupportedCipher(file.cipherName)
        }

        var decryptionKey: Data?
        if file.isEncrypted {
            guard let passphrase, !passphrase.isEmpty else {
                throw KeyImportError.passphraseRequired
            }
            decryptionKey = Data(passphrase.utf8)
        }

        let key: Curve25519.Signing.PrivateKey
        do {
            key = try Curve25519.Signing.PrivateKey(sshEd25519: file.canonicalText, decryptionKey: decryptionKey)
        } catch {
            throw file.isEncrypted ? KeyImportError.wrongPassphrase : KeyImportError.damaged
        }

        // The private key must belong to the public key in the header, whose
        // fingerprint is the one Stick shows.
        guard publicKeyBlob(for: key.publicKey) == file.publicKeyBlob else {
            throw KeyImportError.damaged
        }
        return ImportedKey(file: file, rawPrivateKey: key.rawRepresentation)
    }

    /// The SSH wire format of an ed25519 public key: its type name, then its 32 bytes,
    /// each after a four-byte length.
    static func publicKeyBlob(for publicKey: Curve25519.Signing.PublicKey) -> Data {
        var blob = Data()
        for field in [Data("ssh-ed25519".utf8), publicKey.rawRepresentation] {
            withUnsafeBytes(of: UInt32(field.count).bigEndian) { blob.append(contentsOf: $0) }
            blob.append(field)
        }
        return blob
    }
}
