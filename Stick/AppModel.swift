import CryptoKit
import Foundation
import Network
import Observation
import StickCore

/// What the screens share: the saved key and the vault that unlocks it, the cluster's
/// connection profile, the connections for blocks and for files, the block being run,
/// past runs, the terminal's shell, and where the logs of jobs Stick has read are.
@Observable
final class AppModel {
    /// The words iOS shows when it asks for Face ID or the passcode.
    static let unlockReason = "Unlock your SSH key"

    /// The profile a new install starts with: the cluster Stick is tested against, whose
    /// operators ask that files move through its transfer node. The username stays blank
    /// until the user types it.
    static let defaultProfile = ConnectionProfile(
        host: "login.explorer.northeastern.edu",
        username: "",
        filesHost: "xfer.discovery.neu.edu"
    )

    /// Where the profile is saved in `UserDefaults`.
    static let profileKey = "connectionProfile"

    /// Where the pinned folders are saved in `UserDefaults`.
    static let pinnedFoldersKey = "pinnedFolders"

    let store: any KeyStore
    let vault: KeyVault
    let hostKeys: HostKeyStore
    let history: HistoryStore
    /// Where the logs of jobs Stick has read are, for once Slurm no longer reports them.
    let jobLogs: JobLogStore
    private let defaults: UserDefaults
    /// Where files shared from other apps wait, or `nil` without the App Group.
    private let sharedInbox: SharedInbox?

    /// The saved key's public details, or `nil` before a key is imported.
    private(set) var keyInfo: StoredKeyInfo?

    /// Whether the key is unlocked, so connecting won't ask for Face ID.
    private(set) var isUnlocked = false

    /// Where and as whom Stick connects.
    private(set) var profile: ConnectionProfile

    /// The connection for the current profile, where blocks run.
    private(set) var connection: ConnectionManager

    /// The connection files move over: a session on the profile's files host, or
    /// `connection` itself when the profile has none.
    private(set) var files: ConnectionManager

    /// Whether an SSH session is open now.
    private(set) var isConnected = false

    /// What the network watcher read last, or `nil` before its first reading.
    private(set) var network: NetworkState?

    /// The host key pinned for the current profile's host, or `nil` before the first connection.
    private(set) var pinnedHostKey: PinnedHostKey?

    /// The host key pinned for the files host, or `nil` before its first connection and
    /// when files go through the profile's host.
    private(set) var pinnedFilesHostKey: PinnedHostKey?

    /// The pasted block and its run, kept while screens come and go.
    let blockRun = RunModel()

    /// The terminal's shell, kept while screens come and go.
    let terminal = TerminalModel()

    /// Past runs, newest first, as the history last read them.
    private(set) var records: [RunRecord] = []

    /// Folders pinned to the Files screen, as absolute paths on the files host, in the
    /// order they were pinned.
    private(set) var pinnedFolders: [String]

    /// Files picked for uploading since Stick started, oldest first, until cleared.
    private(set) var uploads: [UploadItem] = []

    /// Files shared to Stick from other apps, waiting to be uploaded, oldest first.
    private(set) var sharedFiles: [URL] = []

    init(
        store: any KeyStore = KeychainKeyStore(),
        hostKeys: HostKeyStore = HostKeyStore(),
        history: HistoryStore = HistoryStore(),
        defaults: UserDefaults = .standard,
        sharedInbox: SharedInbox? = SharedInbox.inAppGroup(),
        jobLogs: JobLogStore = JobLogStore()
    ) {
        let vault = KeyVault(store: store)
        let saved = defaults.data(forKey: Self.profileKey)
            .flatMap { try? JSONDecoder().decode(ConnectionProfile.self, from: $0) }
        let profile = saved ?? Self.defaultProfile
        self.store = store
        self.vault = vault
        self.hostKeys = hostKeys
        self.history = history
        self.jobLogs = jobLogs
        self.defaults = defaults
        self.sharedInbox = sharedInbox
        self.profile = profile
        pinnedFolders = defaults.stringArray(forKey: Self.pinnedFoldersKey) ?? []
        let connection = ConnectionManager(profile: profile, vault: vault, hostKeys: hostKeys, unlockReason: Self.unlockReason)
        self.connection = connection
        files = Self.filesConnection(for: profile, sharing: connection, vault: vault, hostKeys: hostKeys)
        sharedFiles = sharedInbox?.files() ?? []
    }

    /// The connection files move over: a new one for a separate files host, or
    /// `connection`, so both share one session.
    private static func filesConnection(
        for profile: ConnectionProfile,
        sharing connection: ConnectionManager,
        vault: KeyVault,
        hostKeys: HostKeyStore
    ) -> ConnectionManager {
        guard profile.separateFilesHost != nil else { return connection }
        return ConnectionManager(profile: profile.filesProfile, vault: vault, hostKeys: hostKeys, unlockReason: unlockReason)
    }

    /// Reads the saved key's details, the connection's state, the pinned host keys and
    /// the files shared to Stick again, without Face ID.
    func refresh() async {
        sharedFiles = sharedInbox?.files() ?? []
        keyInfo = try? await store.info(name: KeyVault.defaultName)
        isUnlocked = await vault.isUnlocked
        isConnected = await connection.isConnected
        pinnedHostKey = try? await hostKeys.pinnedKey(host: profile.host, port: profile.port)
        if let filesHost = profile.separateFilesHost {
            pinnedFilesHostKey = try? await hostKeys.pinnedKey(host: filesHost, port: profile.port)
        } else {
            pinnedFilesHostKey = nil
        }
    }

    /// Saves an imported key in place of the one before, locks the vault and closes
    /// the sessions that used the old key.
    func save(_ key: ImportedKey) async throws {
        try await store.save(key, name: KeyVault.defaultName)
        await vault.lock()
        await disconnectAll()
        await refresh()
    }

    /// Deletes the saved key and closes the sessions that used it.
    func deleteKey() async throws {
        try await store.delete(name: KeyVault.defaultName)
        await vault.lock()
        await disconnectAll()
        await refresh()
    }

    /// Unlocks the key with Face ID or the passcode, unless it is already unlocked.
    func unlock() async throws {
        _ = try await vault.privateKey(reason: Self.unlockReason)
        await refresh()
    }

    /// Saves a changed profile, and closes the connections made for the old one.
    func saveProfile(_ newProfile: ConnectionProfile) async {
        guard newProfile != profile else { return }
        await disconnectAll()
        profile = newProfile
        defaults.set(try? JSONEncoder().encode(newProfile), forKey: Self.profileKey)
        connection = ConnectionManager(profile: newProfile, vault: vault, hostKeys: hostKeys, unlockReason: Self.unlockReason)
        files = Self.filesConnection(for: newProfile, sharing: connection, vault: vault, hostKeys: hostKeys)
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

    /// The files host's home folder as SFTP reports it: a check that files can move.
    /// The first call connects, which asks for Face ID when the key is locked.
    func homeFolder() async throws -> String {
        do {
            let folder = try await FileService(connection: files).homeFolder()
            await refresh()
            return folder
        } catch {
            await refresh()
            throw error
        }
    }

    /// Lists a folder on the files host. The first call connects, which asks for Face ID
    /// when the key is locked.
    func listFolder(_ path: String) async throws -> RemoteFolder {
        do {
            let folder = try await FileService(connection: files).list(path)
            await refresh()
            return folder
        } catch {
            await refresh()
            throw error
        }
    }

    /// Pins a folder to the Files screen, after the others, unless it is pinned already.
    func pin(folder path: String) {
        guard !pinnedFolders.contains(path) else { return }
        pinnedFolders.append(path)
        defaults.set(pinnedFolders, forKey: Self.pinnedFoldersKey)
    }

    /// Takes a folder off the Files screen.
    func unpin(folder path: String) {
        pinnedFolders.removeAll { $0 == path }
        defaults.set(pinnedFolders, forKey: Self.pinnedFoldersKey)
    }

    /// Copies picked files into Stick's temporary folder, where they stay readable, then
    /// uploads them one after another into `folder`, an absolute path on the files host.
    func upload(files urls: [URL], to folder: String) async {
        for id in queue(urls, to: folder).compactMap({ $0 }) {
            await send(id, replacing: false)
        }
    }

    /// Reads the files shared to Stick again, as when Stick comes back from the share sheet.
    func loadSharedFiles() {
        sharedFiles = sharedInbox?.files() ?? []
    }

    /// Deletes a shared file without uploading it.
    func discardShared(_ file: URL) {
        sharedInbox?.remove(file)
        loadSharedFiles()
    }

    /// Starts uploading every shared file into `folder`, `~` or an absolute path, and
    /// takes them out of the inbox once Stick has its own copies. Returns the folder as an
    /// absolute path, which the uploads are listed under.
    func uploadShared(to folder: String) async throws -> String {
        let target: String
        if folder == "~" {
            target = try await FileService(connection: files).homeFolder()
        } else {
            target = folder
        }
        let waiting = sharedFiles
        let queued = queue(waiting, to: target)
        for (file, id) in zip(waiting, queued) where id != nil {
            sharedInbox?.remove(file)
        }
        loadSharedFiles()
        Task {
            for id in queued.compactMap({ $0 }) {
                await self.send(id, replacing: false)
            }
        }
        return target
    }

    /// Copies files into Stick's temporary folder, where they stay readable, and lists them
    /// as uploads into `folder`. Returns each file's upload in order, or `nil` for a file
    /// that couldn't be read.
    private func queue(_ urls: [URL], to folder: String) -> [UUID?] {
        urls.map { url -> UUID? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let copy = try Self.copyForUpload(url)
                let item = UploadItem(name: url.lastPathComponent, folder: folder, localCopy: copy, status: .sending(fraction: 0))
                uploads.append(item)
                return item.id
            } catch {
                uploads.append(UploadItem(
                    name: url.lastPathComponent,
                    folder: folder,
                    localCopy: nil,
                    status: .failed(message: "Stick couldn’t read this file on the phone.")
                ))
                return nil
            }
        }
    }

    /// Uploads a file again, replacing the one that has its name on the cluster.
    func replace(_ item: UploadItem) async {
        await send(item.id, replacing: true)
    }

    /// Tries a stopped upload again.
    func retry(_ item: UploadItem) async {
        await send(item.id, replacing: false)
    }

    /// Forgets the uploads that aren't sending, and deletes Stick's copies of their files.
    func clearUploads() {
        for item in uploads where !item.isSending {
            Self.deleteCopy(of: item)
        }
        uploads.removeAll { !$0.isSending }
    }

    /// Sends one picked file, keeping its status up to date as it goes.
    private func send(_ id: UUID, replacing: Bool) async {
        guard let item = uploads.first(where: { $0.id == id }), let copy = item.localCopy else { return }
        setStatus(.sending(fraction: 0), of: id)
        do {
            let service = FileService(connection: files)
            let result = try await service.upload(copy, to: item.folder, as: item.name, replacing: replacing) { progress in
                Task { @MainActor in
                    self.showProgress(progress.fraction, of: id)
                }
            }
            setStatus(.finished(result), of: id)
            Self.deleteCopy(of: item)
        } catch FileError.alreadyExists {
            setStatus(.exists, of: id)
        } catch {
            setStatus(.failed(message: Self.message(for: error)), of: id)
        }
        await refresh()
    }

    private func setStatus(_ status: UploadItem.Status, of id: UUID) {
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        uploads[index].status = status
    }

    /// Moves a sending upload's bar on; a late report never undoes its ending.
    private func showProgress(_ fraction: Double, of id: UUID) {
        guard let index = uploads.firstIndex(where: { $0.id == id }), uploads[index].isSending else { return }
        uploads[index].status = .sending(fraction: fraction)
    }

    /// A copy of a picked file, in a new folder inside Stick's temporary folder.
    private static func copyForUpload(_ url: URL) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Uploads").appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return copy
    }

    /// Deletes the folder that holds Stick's copy of an upload's file.
    private static func deleteCopy(of item: UploadItem) {
        guard let copy = item.localCopy else { return }
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    /// Downloads a file from the files host into a new folder in Stick's caches, for a
    /// look, and returns where it is on the phone. The first call connects, which asks
    /// for Face ID when the key is locked. Nothing is left behind when it fails.
    func download(_ path: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> URL {
        let folder = URL.cachesDirectory.appending(path: "Downloads").appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let result = try await FileService(connection: files).download(path, into: folder) { report in
                Task { @MainActor in
                    progress(report.fraction)
                }
            }
            await refresh()
            return result.file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            await refresh()
            throw error
        }
    }

    /// Deletes a file `download` returned, with the folder made for it.
    func discardDownload(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent == "Downloads" else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Plain words for an error from Stick's core, for the screen.
    static func message(for error: any Error) -> String {
        switch error {
        case let error as FileError:
            error.message
        case let error as ConnectionError:
            error.message
        case let error as HostKeyError:
            error.message
        case let error as KeyStoreError:
            error.message
        default:
            error.localizedDescription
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

    /// Opens a shell for the terminal on the login host, unless one is opening or open.
    /// The first shell connects, which asks for Face ID when the key is locked.
    func openTerminal() {
        terminal.open(on: connection)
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

    /// Forgets the saved key of the host files go through, so its next connection asks
    /// again. Without a files host, that is the login host's key.
    func forgetFilesHostKey() async throws {
        let filesProfile = profile.filesProfile
        await files.disconnect()
        try await hostKeys.forget(host: filesProfile.host, port: filesProfile.port)
        await refresh()
    }

    /// Forgets every saved host key, as when their file can't be read.
    func forgetAllHostKeys() async throws {
        await disconnectAll()
        try await hostKeys.forgetAll()
        await refresh()
    }

    /// Closes the sessions.
    func disconnect() async {
        await disconnectAll()
        await refresh()
    }

    /// Closes the session for blocks, and the one for files when it is separate.
    private func disconnectAll() async {
        await connection.disconnect()
        if files !== connection {
            await files.disconnect()
        }
    }

    /// Closes the sessions whenever the network changes in a way a TCP connection doesn't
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

    /// Keeps each network reading for the Connection screen, and closes the sessions
    /// when a change ends them. Returns when the readings end.
    func follow(_ readings: AsyncStream<NetworkState>) async {
        var previous: NetworkState?
        for await state in readings {
            network = state
            if state.endsSessions(after: previous) {
                await disconnectAll()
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
