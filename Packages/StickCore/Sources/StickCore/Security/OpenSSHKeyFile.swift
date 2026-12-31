import CryptoKit
import Foundation

/// The readable part of an OpenSSH private key file.
///
/// An `openssh-key-v1` file starts with a header that is never encrypted: it names
/// the cipher that protects the private key and holds the public key. Reading the
/// header first lets Stick ask for a passphrase only when the key has one, and show
/// the key's fingerprint the way `ssh-keygen -l` prints it.
public struct OpenSSHKeyFile: Sendable, Equatable {
    /// The key type, such as `ssh-ed25519` or `ssh-rsa`.
    public let keyType: String

    /// The cipher that protects the private key: `none` when it has no passphrase.
    public let cipherName: String

    /// The public key in SSH wire format.
    public let publicKeyBlob: Data

    /// The file in a clean form: the armor lines around the base64 body, with Unix
    /// line endings. This is the text handed to the SSH library.
    public let canonicalText: String

    /// Whether a passphrase protects the private key.
    public var isEncrypted: Bool { cipherName != "none" }

    /// The fingerprint as `ssh-keygen -l` prints it: `SHA256:` and 43 base64 characters.
    public var fingerprint: String {
        let digest = Data(SHA256.hash(data: publicKeyBlob))
        return "SHA256:" + digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The public key as one line of an `authorized_keys` file, without a comment.
    public var publicKeyLine: String {
        keyType + " " + publicKeyBlob.base64EncodedString()
    }

    private static let beginLine = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let endLine = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = Array("openssh-key-v1".utf8) + [0]

    /// Reads the header of an OpenSSH private key file.
    ///
    /// The text may have Windows line endings, spaces around it, or its lines joined
    /// by spaces, as happens when a key is copied out of a web page.
    ///
    /// - Throws: `KeyImportError.publicKeyInstead` for a `.pub` file,
    ///   `.notAnOpenSSHKey` for anything that is not a complete OpenSSH private key,
    ///   and `.multipleKeys` for a file that holds more than one key.
    public init(text: String) throws {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if ["ssh-", "ecdsa-", "sk-"].contains(where: { unified.hasPrefix($0) }) {
            throw KeyImportError.publicKeyInstead
        }
        guard let begin = unified.range(of: Self.beginLine),
              let end = unified.range(of: Self.endLine, range: begin.upperBound..<unified.endIndex)
        else {
            throw KeyImportError.notAnOpenSSHKey
        }
        let body = String(unified[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace })
        guard let raw = Data(base64Encoded: body) else {
            throw KeyImportError.notAnOpenSSHKey
        }

        var reader = SSHWireReader(raw)
        guard reader.read(count: Self.magic.count) == Self.magic,
              let cipher = reader.readString().flatMap({ String(bytes: $0, encoding: .utf8) }),
              reader.readString() != nil, // key derivation name
              reader.readString() != nil, // key derivation options
              let keyCount = reader.readUInt32(),
              let blob = reader.readString()
        else {
            throw KeyImportError.notAnOpenSSHKey
        }
        guard keyCount == 1 else {
            throw KeyImportError.multipleKeys
        }
        var blobReader = SSHWireReader(Data(blob))
        guard let typeBytes = blobReader.readString(),
              let type = String(bytes: typeBytes, encoding: .utf8)
        else {
            throw KeyImportError.notAnOpenSSHKey
        }

        keyType = type
        cipherName = cipher
        publicKeyBlob = Data(blob)
        canonicalText = [
            Self.beginLine,
            raw.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]),
            Self.endLine,
        ].joined(separator: "\n") + "\n"
    }
}

/// Reads the big-endian integers and length-prefixed strings of the SSH wire format.
/// Every read returns `nil` rather than run past the end.
struct SSHWireReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        bytes = Array(data)
    }

    mutating func read(count: Int) -> [UInt8]? {
        guard count >= 0, count <= bytes.count - offset else { return nil }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }

    mutating func readUInt32() -> UInt32? {
        read(count: 4)?.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    mutating func readString() -> [UInt8]? {
        guard let length = readUInt32() else { return nil }
        return read(count: Int(length))
    }
}
