import Foundation

/// Holds the unlocked private key while Stick is in use, so reconnects and quick app
/// switches don't ask for Face ID again. After more than five minutes away, Stick
/// forgets the key, and the next connection asks again.
public actor KeyVault {
    /// How long Stick can be away before it forgets the key.
    public static let awayLimit: Duration = .seconds(5 * 60)

    /// The name the app saves its key under.
    public static let defaultName = "default"

    private let store: any KeyStore
    private let name: String
    private var unlocked: Data?
    private var unlocking: Task<Data, any Error>?
    private var wentAwayAt: ContinuousClock.Instant?

    public init(store: any KeyStore, name: String = KeyVault.defaultName) {
        self.store = store
        self.name = name
    }

    /// Whether the key is in memory, so the next connection won't ask for Face ID.
    public var isUnlocked: Bool {
        unlocked != nil
    }

    /// The private key: from memory when it is unlocked, otherwise from the store,
    /// which asks for Face ID or the passcode. Calls made while Face ID is showing
    /// share its answer.
    public func privateKey(reason: String) async throws -> Data {
        if let unlocked {
            return unlocked
        }
        if let unlocking {
            return try await unlocking.value
        }
        let task = Task { [store, name] in
            try await store.privateKey(name: name, reason: reason)
        }
        unlocking = task
        defer { unlocking = nil }
        let key = try await task.value
        unlocked = key
        return key
    }

    /// Call when Stick goes to the background.
    public func wentAway(at time: ContinuousClock.Instant = .now) {
        wentAwayAt = time
    }

    /// Call when Stick comes back. Forgets the key after more than five minutes away.
    public func cameBack(at time: ContinuousClock.Instant = .now) {
        if let wentAwayAt, wentAwayAt.duration(to: time) > Self.awayLimit {
            unlocked = nil
        }
        wentAwayAt = nil
    }

    /// Forgets the key now, as after it is replaced or deleted.
    public func lock() {
        unlocked = nil
    }
}
