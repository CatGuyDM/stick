import CryptoKit
import Foundation
import Network
import Observation
import StickCore

/// What the screens share: the saved key and the vault that unlocks it, the cluster's
/// connection profile, the connection itself, the block being run, and past runs.
@Observable
final class AppModel {
    /// The words iOS shows when it asks for Face ID or the passcode.
    static let unlockReason = "Unlock your SSH key"

    /// The profile a new install starts with: the cluster Stick is tested against.
    /// The username stays blank until the user types it.
    static let defaultProfile = ConnectionProfile(host: "login.explorer.northeastern.edu", username: "")

    /// Where the profile is saved in `UserDefaults`.
    static let profileKey = "connectionProfile"

    let store: any KeyStore
    let vault: KeyVault
    let hostKeys: HostKeyStore
    let history: HistoryStore
    private let defaults: UserDefaults

    /// The saved key's public details, or `nil` before a key is imported.
    private(set) var keyInfo: StoredKeyInfo?

    /// Whether the key is unlocked, so connecting won't ask for Face ID.
    private(set) var isUnlocked = false

    /// Where and as whom Stick connects.
    private(set) var profile: ConnectionProfile

    /// The connection for the current profile.
    private(set) var connection: ConnectionManager

    /// Whether an SSH session is open now.
    private(set) var isConnected = false

    /// What the network watcher read last, or `nil` before its first reading.
    private(set) var network: NetworkState?

    /// The host key pinned for the current profile's host, or `nil` before the first connection.
    private(set) var pinnedHostKey: PinnedHostKey?

    /// The pasted block and its run, kept while screens come and go.
    let blockRun = RunModel()

    /// Past runs, newest first, as the history last read them.
    private(set) var records: [RunRecord] = []

    init(
        store: any KeyStore = KeychainKeyStore(),
        hostKeys: HostKeyStore = HostKeyStore(),
        history: HistoryStore = HistoryStore(),
        defaults: UserDefaults = .standard
    ) {
        let vault = KeyVault(store: store)
        let saved = defaults.data(forKey: Self.profileKey)
            .flatMap { try? JSONDecoder().decode(ConnectionProfile.self, from: $0) }
        let profile = saved ?? Self.defaultProfile
        self.store = store
        self.vault = vault
        self.hostKeys = hostKeys
        self.history = history
        self.defaults = defaults
        self.profile = profile
        connection = ConnectionManager(profile: profile, vault: vault, hostKeys: hostKeys, unlockReason: Self.unlockReason)
    }

    /// Reads the saved key's details, the connection's state and the pinned host key
    /// again, without Face ID.
    func refresh() async {
        keyInfo = try? await store.info(name: KeyVault.defaultName)
        isUnlocked = await vault.isUnlocked
        isConnected = await connection.isConnected
        pinnedHostKey = try? await hostKeys.pinnedKey(host: profile.host, port: profile.port)
    }

    /// Saves an imported key in place of the one before, locks the vault and closes
    /// the session that used the old key.
    func save(_ key: ImportedKey) async throws {
        try await store.save(key, name: KeyVault.defaultName)
        await vault.lock()
        await connection.disconnect()
        await refresh()
    }

    /// Deletes the saved key and closes the session that used it.
    func deleteKey() async throws {
        try await store.delete(name: KeyVault.defaultName)
        await vault.lock()
        await connection.disconnect()
        await refresh()
    }

    /// Unlocks the key with Face ID or the passcode, unless it is already unlocked.
    func unlock() async throws {
        _ = try await vault.privateKey(reason: Self.unlockReason)
        await refresh()
    }

    /// Saves a changed profile, and closes the connection made for the old one.
    func saveProfile(_ newProfile: ConnectionProfile) async {
        guard newProfile != profile else { return }
        await connection.disconnect()
        profile = newProfile
        defaults.set(try? JSONEncoder().encode(newProfile), forKey: Self.profileKey)
        connection = ConnectionManager(profile: newProfile, vault: vault, hostKeys: hostKeys, unlockReason: Self.unlockReason)
        await refresh()
    }

    /// Runs a command on the cluster and returns what it printed. The first run
    /// connects, which asks for Face ID when the key is locked.
    func run(_ command: String) async throws -> String {
        do {
            let output = try await connection.run(command)
            await refresh()
            return output
        } catch {
            await refresh()
            throw error
        }
    }

    /// Runs the pasted block, then saves the run to the history.
    func runBlock() async {
        await blockRun.run(on: connection)
        if let record = blockRun.record(host: profile.host) {
            try? await history.save(record)
            await loadHistory()
        }
        await refresh()
    }

    /// Reads the saved runs again.
    func loadHistory() async {
        records = (try? await history.records()) ?? []
    }

    /// Deletes one saved run.
    func deleteRecord(_ record: RunRecord) async {
        try? await history.delete(id: record.id)
        await loadHistory()
    }

    /// Deletes every saved run.
    func clearHistory() async {
        try? await history.deleteAll()
        await loadHistory()
    }

    /// Pins a host key the user has checked.
    func trust(_ key: SSHPublicKey, host: String, port: Int) async throws {
        try await hostKeys.pin(key, host: host, port: port)
        await refresh()
    }

    /// Forgets the current host's saved key, so the next connection asks again.
    func forgetHostKey() async throws {
        await connection.disconnect()
        try await hostKeys.forget(host: profile.host, port: profile.port)
        await refresh()
    }

    /// Forgets every saved host key, as when their file can't be read.
    func forgetAllHostKeys() async throws {
        await connection.disconnect()
        try await hostKeys.forgetAll()
        await refresh()
    }

    /// Closes the session.
    func disconnect() async {
        await connection.disconnect()
        await refresh()
    }

    /// Closes the session whenever the network changes in a way a TCP connection doesn't
    /// survive, such as airplane mode or a move between Wi-Fi and cellular. The next
    /// command then reconnects at once instead of waiting on a dead connection. Runs
    /// until the task that calls it is cancelled.
    func watchNetwork() async {
        let (readings, continuation) = AsyncStream.makeStream(of: NetworkState.self)
        let monitor = NWPathMonitor()
        // Marked @Sendable so it runs on the monitor's queue, not on the main actor.
        monitor.pathUpdateHandler = { @Sendable path in
            let interface = path.availableInterfaces.first
            continuation.yield(NetworkState(
                isUsable: path.status == .satisfied,
                interface: interface?.name,
                kind: interface.map { AppModel.kind(of: $0.type) }
            ))
        }
        monitor.start(queue: DispatchQueue(label: "Stick network watcher"))
        defer { monitor.cancel() }
        await follow(readings)
    }

    /// Keeps each network reading for the Connection screen, and closes the session
    /// when a change ends it. Returns when the readings end.
    func follow(_ readings: AsyncStream<NetworkState>) async {
        var previous: NetworkState?
        for await state in readings {
            network = state
            if state.endsSessions(after: previous) {
                await connection.disconnect()
                await refresh()
            }
            previous = state
        }
    }

    /// The kind of network an interface belongs to. Nonisolated, because the
    /// watcher calls it on the monitor's queue.
    private nonisolated static func kind(of type: NWInterface.InterfaceType) -> NetworkState.Kind {
        switch type {
        case .wifi:
            .wifi
        case .cellular:
            .cellular
        case .wiredEthernet:
            .ethernet
        default:
            .other
        }
    }

    /// Call when Stick goes to the background.
    func wentAway() async {
        await vault.wentAway()
    }

    /// Call when Stick comes back. After more than five minutes away, the key is locked again.
    func cameBack() async {
        await vault.cameBack()
        await refresh()
    }

    #if DEBUG
    /// Pins a made-up key for the current host, so the next connection shows the
    /// changed-key warning. For checking that warning on a device; debug builds only.
    func pinWrongHostKeyForTesting() async throws {
        var blob = Data()
        let fields = [Data("ssh-ed25519".utf8), Curve25519.Signing.PrivateKey().publicKey.rawRepresentation]
        for field in fields {
            withUnsafeBytes(of: UInt32(field.count).bigEndian) { blob.append(contentsOf: $0) }
            blob.append(field)
        }
        guard let key = SSHPublicKey(line: "ssh-ed25519 " + blob.base64EncodedString()) else { return }
        await connection.disconnect()
        try await hostKeys.pin(key, host: profile.host, port: profile.port)
        await refresh()
    }
    #endif
}
