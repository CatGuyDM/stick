import Foundation

/// The public details of a saved key, readable without Face ID.
public struct StoredKeyInfo: Codable, Sendable, Equatable {
    /// The key type, such as `ssh-ed25519`.
    public let keyType: String
    /// The fingerprint as `ssh-keygen -l` prints it.
    public let fingerprint: String
    /// The public key as one line of an `authorized_keys` file.
    public let publicKeyLine: String

    public init(_ key: ImportedKey) {
        keyType = key.file.keyType
        fingerprint = key.file.fingerprint
        publicKeyLine = key.file.publicKeyLine
    }
}

/// Why a saved key could not be stored or read. `message` explains it for the screen.
public enum KeyStoreError: Error, Equatable, Sendable {
    /// No key is saved under that name.
    case noKey
    /// Face ID or the passcode was cancelled.
    case cancelled
    /// The Keychain returned something other than a key.
    case unreadable
    /// Any other Keychain failure, with its status code.
    case keychain(Int32)

    /// One sentence for the screen.
    public var message: String {
        switch self {
        case .noKey:
            "No key is saved yet. Import one first."
        case .cancelled:
            "Face ID was cancelled, so the key stayed locked."
        case .unreadable:
            "The saved key can’t be read. Import it again."
        case .keychain(let status):
            "The Keychain refused, with error \(status)."
        }
    }
}

/// Where Stick keeps private keys: the Keychain in the app, memory in tests and previews.
public protocol KeyStore: Sendable {
    /// Saves a key under a name, replacing any key saved under that name before.
    func save(_ key: ImportedKey, name: String) async throws
    /// The public details of the key saved under a name, read without Face ID,
    /// or `nil` when there is none.
    func info(name: String) async throws -> StoredKeyInfo?
    /// The private key saved under a name. The Keychain asks for Face ID or the
    /// passcode first, showing `reason`.
    func privateKey(name: String, reason: String) async throws -> Data
    /// Deletes the key saved under a name, if there is one.
    func delete(name: String) async throws
}

/// Keeps keys in memory instead of the Keychain, for tests and SwiftUI previews.
/// `unlockCount` counts private-key reads, which stand for Face ID prompts.
public actor InMemoryKeyStore: KeyStore {
    public private(set) var unlockCount = 0
    private var keys: [String: ImportedKey] = [:]
    private var cancelNext = false
    private let unlockDelay: Duration

    /// - Parameter unlockDelay: how long each private-key read takes, as Face ID would.
    public init(unlockDelay: Duration = .zero) {
        self.unlockDelay = unlockDelay
    }

    public func save(_ key: ImportedKey, name: String) async throws {
        keys[name] = key
    }

    public func info(name: String) async throws -> StoredKeyInfo? {
        keys[name].map(StoredKeyInfo.init)
    }

    public func privateKey(name: String, reason: String) async throws -> Data {
        unlockCount += 1
        if unlockDelay > .zero {
            try await Task.sleep(for: unlockDelay)
        }
        if cancelNext {
            cancelNext = false
            throw KeyStoreError.cancelled
        }
        guard let key = keys[name] else {
            throw KeyStoreError.noKey
        }
        return key.rawPrivateKey
    }

    public func delete(name: String) async throws {
        keys[name] = nil
    }

    /// Makes the next private-key read fail as if Face ID had been cancelled.
    public func cancelNextUnlock() {
        cancelNext = true
    }
}
