import Foundation
import StickCore
import Testing
@testable import Stick

/// A throwaway ed25519 key made with ssh-keygen for these tests. It opens nothing.
private let testKeyText = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDSiktlbB3hTKLBA8YIv1nsamZcT2NQD/4q1xvhyp5MmwAAAJi+9/O5vvfz
uQAAAAtzc2gtZWQyNTUxOQAAACDSiktlbB3hTKLBA8YIv1nsamZcT2NQD/4q1xvhyp5Mmw
AAAED5yuJ1M/sf66DGaJUsDrcQb+q1E3fyuZJRtYAdvXvXhtKKS2VsHeFMosEDxgi/Wexq
ZlxPY1AP/irXG+HKnkybAAAAEHRlc3R1c2VyQGV4YW1wbGUBAgMEBQ==
-----END OPENSSH PRIVATE KEY-----
"""

/// Settings of their own for one test, so tests never touch the app's.
private func freshDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "AppModelTests-" + UUID().uuidString))
}

/// A model over memory and throwaway files: never the app's own Keychain, settings,
/// saved host keys or shared inbox.
@MainActor
private func makeModel(
    store: InMemoryKeyStore = InMemoryKeyStore(),
    defaults: UserDefaults,
    inbox: SharedInbox = scratchInbox()
) -> AppModel {
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "AppModelTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    return AppModel(store: store, hostKeys: hostKeys, defaults: defaults, sharedInbox: inbox)
}

/// An empty inbox of its own, for one test.
private func scratchInbox() -> SharedInbox {
    SharedInbox(folder: URL.temporaryDirectory.appending(path: "AppModelTests-inbox-" + UUID().uuidString))
}

/// A file outside the inbox, as another app would share it.
private func sharedFile(named name: String) throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: "AppModelTests-shared-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: name)
    try Data("print(1)".utf8).write(to: file)
    return file
}

@MainActor
@Suite("App model")
struct AppModelTests {
    @Test("Saving a key shows its details, locked")
    func saveShowsDetails() async throws {
        let model = try makeModel(defaults: freshDefaults())
        let key = try KeyImporter.importKey(from: testKeyText)
        try await model.save(key)
        #expect(model.keyInfo?.fingerprint == key.file.fingerprint)
        #expect(!model.isUnlocked)
    }

    @Test("Unlocking asks once and then stays unlocked")
    func unlockAsksOnce() async throws {
        let store = InMemoryKeyStore()
        let model = try makeModel(store: store, defaults: freshDefaults())
        try await model.save(KeyImporter.importKey(from: testKeyText))
        try await model.unlock()
        try await model.unlock()
        let asks = await store.unlockCount
        #expect(model.isUnlocked)
        #expect(asks == 1)
    }

    @Test("Deleting the key clears it and locks the vault")
    func deleteClears() async throws {
        let model = try makeModel(defaults: freshDefaults())
        try await model.save(KeyImporter.importKey(from: testKeyText))
        try await model.unlock()
        try await model.deleteKey()
        #expect(model.keyInfo == nil)
        #expect(!model.isUnlocked)
    }

    @Test("A new install starts with the default host, port 22 and no username")
    func defaultProfile() throws {
        let model = try makeModel(defaults: freshDefaults())
        #expect(model.profile == AppModel.defaultProfile)
        #expect(model.profile.port == 22)
        #expect(model.profile.username.isEmpty)
        #expect(!model.profile.isComplete)
    }

    @Test("A saved profile is read back after a restart, with a connection for it")
    func profileSurvivesRestart() async throws {
        let defaults = try freshDefaults()
        let model = makeModel(defaults: defaults)
        let profile = ConnectionProfile(host: "cluster.example.edu", port: 2222, username: "testuser")
        await model.saveProfile(profile)
        #expect(model.connection.profile == profile)
        let restarted = makeModel(defaults: defaults)
        #expect(restarted.profile == profile)
        #expect(restarted.connection.profile == profile)
    }

    @Test("A trusted host key shows as saved, and forgetting it clears it")
    func trustAndForget() async throws {
        let model = try makeModel(defaults: freshDefaults())
        await model.saveProfile(ConnectionProfile(host: "cluster.example.edu", username: "testuser"))
        let file = try KeyImporter.importKey(from: testKeyText).file
        let key = try #require(SSHPublicKey(line: file.publicKeyLine))
        try await model.trust(key, host: "cluster.example.edu", port: 22)
        #expect(model.pinnedHostKey?.key == key)
        try await model.forgetHostKey()
        #expect(model.pinnedHostKey == nil)
    }

    @Test("A new install moves files through the tested cluster's transfer node")
    func defaultFilesHost() throws {
        let model = try makeModel(defaults: freshDefaults())
        #expect(model.profile.separateFilesHost == "xfer.discovery.neu.edu")
        #expect(model.files !== model.connection)
        #expect(model.files.profile.host == "xfer.discovery.neu.edu")
    }

    @Test("A files host gets a session of its own, with the profile's port and username")
    func separateFilesSession() async throws {
        let model = try makeModel(defaults: freshDefaults())
        await model.saveProfile(ConnectionProfile(
            host: "login.cluster.example.edu",
            port: 2222,
            username: "testuser",
            filesHost: "xfer.cluster.example.edu"
        ))
        #expect(model.files !== model.connection)
        #expect(model.files.profile == ConnectionProfile(host: "xfer.cluster.example.edu", port: 2222, username: "testuser"))
    }

    @Test("Without a files host, files share the session for blocks")
    func sharedFilesSession() async throws {
        let model = try makeModel(defaults: freshDefaults())
        await model.saveProfile(ConnectionProfile(host: "login.cluster.example.edu", username: "testuser"))
        #expect(model.files === model.connection)
    }

    @Test("A trusted files host key shows as saved, and forgetting it clears it")
    func trustAndForgetFilesHostKey() async throws {
        let model = try makeModel(defaults: freshDefaults())
        await model.saveProfile(ConnectionProfile(
            host: "login.cluster.example.edu",
            username: "testuser",
            filesHost: "xfer.cluster.example.edu"
        ))
        let file = try KeyImporter.importKey(from: testKeyText).file
        let key = try #require(SSHPublicKey(line: file.publicKeyLine))
        try await model.trust(key, host: "xfer.cluster.example.edu", port: 22)
        #expect(model.pinnedFilesHostKey?.key == key)
        #expect(model.pinnedHostKey == nil)
        try await model.forgetFilesHostKey()
        #expect(model.pinnedFilesHostKey == nil)
    }

    @Test("Without a files host, forgetting the files host's key forgets the login host's")
    func forgetSharedFilesHostKey() async throws {
        let model = try makeModel(defaults: freshDefaults())
        await model.saveProfile(ConnectionProfile(host: "login.cluster.example.edu", username: "testuser"))
        let file = try KeyImporter.importKey(from: testKeyText).file
        let key = try #require(SSHPublicKey(line: file.publicKeyLine))
        try await model.trust(key, host: "login.cluster.example.edu", port: 22)
        #expect(model.pinnedHostKey?.key == key)
        try await model.forgetFilesHostKey()
        #expect(model.pinnedHostKey == nil)
    }

    @Test("Pinned folders keep their order, skip repeats, and survive a restart")
    func pinnedFolders() throws {
        let defaults = try freshDefaults()
        let model = makeModel(defaults: defaults)
        #expect(model.pinnedFolders.isEmpty)
        model.pin(folder: "/projects/lab/testuser")
        model.pin(folder: "/home/testuser/runs")
        model.pin(folder: "/projects/lab/testuser")
        #expect(model.pinnedFolders == ["/projects/lab/testuser", "/home/testuser/runs"])
        let restarted = makeModel(defaults: defaults)
        #expect(restarted.pinnedFolders == ["/projects/lab/testuser", "/home/testuser/runs"])
        restarted.unpin(folder: "/projects/lab/testuser")
        #expect(restarted.pinnedFolders == ["/home/testuser/runs"])
        #expect(makeModel(defaults: defaults).pinnedFolders == ["/home/testuser/runs"])
    }

    @Test("A picked file Stick can't read shows as failed, without connecting, and clearing forgets it")
    func unreadableUpload() async throws {
        let model = try makeModel(defaults: freshDefaults())
        let missing = URL(filePath: "/nonexistent-" + UUID().uuidString + "/notes.txt")
        await model.upload(files: [missing], to: "/home/testuser")
        #expect(model.uploads.count == 1)
        #expect(model.uploads.first?.name == "notes.txt")
        #expect(model.uploads.first?.localCopy == nil)
        #expect(model.uploads.first?.status == .failed(message: "Stick couldn’t read this file on the phone."))
        #expect(!model.isConnected)
        model.clearUploads()
        #expect(model.uploads.isEmpty)
    }

    @Test("Discarding a download deletes only a folder Stick made for downloads")
    func discardDownload() throws {
        let model = try makeModel(defaults: freshDefaults())
        let base = URL.temporaryDirectory.appending(path: "AppModelTests-" + UUID().uuidString)
        let made = base.appending(path: "Downloads").appending(path: UUID().uuidString)
        let other = base.appending(path: "Elsewhere").appending(path: UUID().uuidString)
        for folder in [made, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appending(path: "loss.png"))
        }
        model.discardDownload(made.appending(path: "loss.png"))
        model.discardDownload(other.appending(path: "loss.png"))
        #expect(!FileManager.default.fileExists(atPath: made.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
        try? FileManager.default.removeItem(at: base)
    }

    @Test("Files shared to Stick show up, and deleting one takes it out of the inbox")
    func sharedFiles() async throws {
        let inbox = scratchInbox()
        try inbox.save(copyOf: sharedFile(named: "tool.py"))
        let model = try makeModel(defaults: freshDefaults(), inbox: inbox)
        #expect(model.sharedFiles.map(\.lastPathComponent) == ["tool.py"])
        let file = try #require(model.sharedFiles.first)
        model.discardShared(file)
        #expect(model.sharedFiles.isEmpty)
        #expect(inbox.files().isEmpty)
    }

    @Test("Uploading shared files to a folder lists them as uploads there and empties the inbox")
    func uploadShared() async throws {
        let inbox = scratchInbox()
        try inbox.save(copyOf: sharedFile(named: "tool.py"))
        try inbox.save(copyOf: sharedFile(named: "loss.png"))
        let model = try makeModel(defaults: freshDefaults(), inbox: inbox)
        let folder = try await model.uploadShared(to: "/home/testuser/runs")
        #expect(folder == "/home/testuser/runs")
        #expect(model.sharedFiles.isEmpty)
        #expect(inbox.files().isEmpty)
        #expect(Set(model.uploads.map(\.name)) == ["tool.py", "loss.png"])
        #expect(model.uploads.allSatisfy { $0.folder == "/home/testuser/runs" && $0.localCopy != nil })
    }

    @Test("The model keeps the network watcher's latest reading")
    func networkReadings() async throws {
        let model = try makeModel(defaults: freshDefaults())
        #expect(model.network == nil)
        let wifi = NetworkState(isUsable: true, interface: "en0", kind: .wifi)
        let offline = NetworkState(isUsable: false, interface: nil)
        let (readings, continuation) = AsyncStream.makeStream(of: NetworkState.self)
        continuation.yield(wifi)
        continuation.yield(offline)
        continuation.finish()
        await model.follow(readings)
        #expect(model.network == offline)
    }
}
