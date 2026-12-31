import CryptoKit
import Foundation

/// An SSH public key in OpenSSH's one-line form: the key type, a space, and the key in
/// SSH wire format as base64. Lines in `.pub`, `authorized_keys` and `known_hosts` files
/// look like this, and so does the text the SSH library gives for a server's host key.
public struct SSHPublicKey: Sendable, Hashable {
    /// The key type, such as `ssh-ed25519`.
    public let keyType: String

    /// The public key in SSH wire format: the key type again, then the key itself.
    public let blob: Data

    /// Reads one public key line, ignoring a trailing comment, extra spaces and Windows
    /// line endings. Returns `nil` for text that is not a public key, or whose stated
    /// type differs from the type inside the key.
    public init?(line: String) {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, let blob = Data(base64Encoded: String(fields[1])) else {
            return nil
        }
        var reader = SSHWireReader(blob)
        guard let type = reader.readString().flatMap({ String(bytes: $0, encoding: .utf8) }),
              type == fields[0],
              reader.readString() != nil // the key itself, or its first part
        else {
            return nil
        }
        keyType = type
        self.blob = blob
    }

    /// The fingerprint as `ssh-keygen -l` prints it: `SHA256:` and 43 base64 characters.
    public var fingerprint: String {
        Self.fingerprint(ofBlob: blob)
    }

    /// The key as one line, without a comment.
    public var line: String {
        keyType + " " + blob.base64EncodedString()
    }

    /// The SHA-256 fingerprint of a public key in wire format, as `ssh-keygen -l` prints it.
    static func fingerprint(ofBlob blob: Data) -> String {
        let digest = Data(SHA256.hash(data: blob))
        return "SHA256:" + digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

extension SSHPublicKey: Codable {
    /// A key is saved as its one-line form, so saved files read like `known_hosts`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let key = SSHPublicKey(line: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an SSH public key line")
        }
        self = key
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(line)
    }
}
