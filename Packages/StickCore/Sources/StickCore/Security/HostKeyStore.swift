import Foundation

/// A host key Stick has pinned: the key a host showed when the user first trusted it.
public struct PinnedHostKey: Codable, Sendable, Equatable {
    /// The host name, in lowercase and without a trailing dot.
    public let host: String
    /// The SSH port.
    public let port: Int
    /// The host's key.
    public let key: SSHPublicKey
    /// When the key was pinned.
    public let pinnedAt: Date
}

/// Why Stick didn't trust the key a host showed. `message` explains it for the screen.
public enum HostKeyError: Error, Equatable, Sendable {
    /// No key is pinned for this host yet: the first connection. Pin `presented` only
    /// after the user has checked its fingerprint.
    case firstConnection(host: String, port: Int, presented: SSHPublicKey)
    /// The host showed a different key from the one pinned for it.
    case changedKey(pinned: PinnedHostKey, presented: SSHPublicKey)
    /// The file of pinned keys can't be read.
    case unreadableStore

    /// One to three sentences for the screen.
    public var message: String {
        switch self {
        case .firstConnection(let host, _, _):
            "Stick hasn’t connected to \(host) before. Check its fingerprint before you trust it."
        case .changedKey(let pinned, _):
            """
            \(pinned.host) showed a different host key from the one Stick saved, so Stick didn’t \
            connect. The server may have been rebuilt, or someone may be intercepting the \
            connection. Check the new fingerprint with the cluster’s operators before you \
            replace the saved key.
            """
        case .unreadableStore:
            """
            Stick can’t read its saved host keys. Forget them all, then check each host’s \
            fingerprint again when you next connect.
            """
        }
    }
}

/// Keeps the host keys Stick has pinned, one per host and port, in a small JSON file.
///
/// The first connection to a host shows its key's fingerprint, and Stick pins the key
/// once the user trusts it. Every later connection must show the same key, or Stick
/// refuses it. Host keys are public, so they need no Keychain. The file is read on
/// every check, which keeps the store simple and always in step with the file.
public actor HostKeyStore {
    /// The app's file, in Application Support.
    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "known_hosts.json")
    }

    private let fileURL: URL

    /// - Parameter fileURL: where the pinned keys are saved. Tests pass a temporary file.
    public init(fileURL: URL = HostKeyStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    /// Checks the key a host showed against the key pinned for it, and returns only
    /// when they match.
    ///
    /// - Throws: `HostKeyError.firstConnection` when no key is pinned for the host,
    ///   `.changedKey` when another key is pinned, and `.unreadableStore` when the
    ///   file can't be read.
    public func verify(_ key: SSHPublicKey, host: String, port: Int) throws {
        guard let pinned = try pinnedKey(host: host, port: port) else {
            throw HostKeyError.firstConnection(host: Self.normalized(host), port: port, presented: key)
        }
        guard pinned.key == key else {
            throw HostKeyError.changedKey(pinned: pinned, presented: key)
        }
    }

    /// The key pinned for a host, or `nil` before the first connection.
    public func pinnedKey(host: String, port: Int) throws -> PinnedHostKey? {
        let host = Self.normalized(host)
        return try load().first { $0.host == host && $0.port == port }
    }

    /// Pins a key for a host, in place of any key pinned for it before.
    public func pin(_ key: SSHPublicKey, host: String, port: Int, at date: Date = .now) throws {
        let host = Self.normalized(host)
        var pins = try load().filter { $0.host != host || $0.port != port }
        pins.append(PinnedHostKey(host: host, port: port, key: key, pinnedAt: date))
        try save(pins)
    }

    /// Forgets the key pinned for a host, so its next connection is a first connection again.
    public func forget(host: String, port: Int) throws {
        let host = Self.normalized(host)
        let pins = try load()
        let kept = pins.filter { $0.host != host || $0.port != port }
        if kept.count < pins.count {
            try save(kept)
        }
    }

    /// Forgets every pinned key, even when the file can't be read.
    public func forgetAll() throws {
        if FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    /// Host names ignore case and a trailing dot, as DNS does.
    static func normalized(_ host: String) -> String {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    private func load() throws -> [PinnedHostKey] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let pins = try? decoder.decode([PinnedHostKey].self, from: data)
        else {
            throw HostKeyError.unreadableStore
        }
        return pins
    }

    private func save(_ pins: [PinnedHostKey]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let sorted = pins.sorted { ($0.host, $0.port) < ($1.host, $1.port) }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try encoder.encode(sorted).write(to: fileURL, options: .atomic)
    }
}
