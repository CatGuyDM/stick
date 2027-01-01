import CryptoKit
import Foundation
import NIOConcurrencyHelpers
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func fixtureText(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// A test server that serves SFTP from a folder of its own, and a file service for it.
private struct FileRig: Sendable {
    let server: TestSSHServer
    let service: FileService
    /// The folder SFTP starts in.
    let folder: URL

    /// Writes `text` to a file at `name` inside the folder.
    func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    /// Makes a folder at `name` inside the folder.
    func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
    }

    /// Makes a symbolic link at `name` inside the folder, leading to `destination`.
    func makeLink(_ name: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: folder.appending(path: name).path(percentEncoded: false),
            withDestinationPath: destination
        )
    }

    /// The bytes of the file at `name` inside the folder, or `nil` when there is none.
    func contents(of name: String) -> Data? {
        try? Data(contentsOf: folder.appending(path: name))
    }

    /// The names in the folder at `name`, the folder itself by default.
    func names(in name: String = ".") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: name).path(percentEncoded: false))
    }

    /// Stops the server and removes the folder.
    func tearDown() async {
        await server.stop()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Starts a server with a new empty folder for SFTP, and a file service that connects
/// to it with the test key and the server's host key pinned.
private func makeFileRig() async throws -> FileRig {
    let folder = URL.temporaryDirectory.appending(path: "FileServiceTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let key = try KeyImporter.importKey(from: fixtureText("test_ed25519"))
    let clientKey = try #require(SSHPublicKey(line: key.file.publicKeyLine))
    let server = try await TestSSHServer.start(acceptedKey: clientKey, sftpFolder: folder) { _ in
        TestSSHServer.Answer(output: "", exitStatus: 127)
    }
    let keyStore = InMemoryKeyStore()
    try await keyStore.save(key, name: KeyVault.defaultName)
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "FileServiceTests-keys-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return FileRig(server: server, service: FileService(connection: manager), folder: folder)
}

/// A local file to upload, with `bytes` in it, in a folder of its own.
private func localFile(named name: String, bytes: Data) throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: "FileServiceTests-local-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try bytes.write(to: url)
    return url
}

/// A new empty folder on this Mac, standing in for one on the phone.
private func localFolder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: "FileServiceTests-inbox-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// The SHA-256 of `bytes`, as sha256sum prints it.
private func sha256(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@Suite("Files over SFTP")
struct FileServiceTests {
    @Test("SFTP starts in the server's folder, and home reports its absolute path")
    func homeFolder() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        let home = try await rig.service.homeFolder()
        #expect(home.hasPrefix("/"))
        #expect(home.hasSuffix("/" + rig.folder.lastPathComponent))
    }

    @Test("A folder lists its files and folders with sizes and dates, without . and ..")
    func listsFolder() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.write("abc", to: "a.txt")
        try rig.write("", to: ".hidden")
        try rig.makeFolder("runs")
        let listing = try await rig.service.list(".")
        #expect(listing.path.hasSuffix("/" + rig.folder.lastPathComponent))
        let byName = Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["a.txt", ".hidden", "runs"])
        #expect(byName["a.txt"]?.kind == .file)
        #expect(byName["a.txt"]?.size == 3)
        #expect(byName["a.txt"]?.path == listing.path + "/a.txt")
        #expect(byName["a.txt"]?.modified != nil)
        #expect(byName["runs"]?.kind == .folder)
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(listing.entries.allSatisfy { !$0.isLink })
    }

    @Test("Links show what they lead to, and a link that leads nowhere shows as other")
    func followsLinks() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.makeFolder("runs")
        try rig.write("abc", to: "a.txt")
        try rig.makeLink("to-runs", to: "runs")
        try rig.makeLink("to-file", to: "a.txt")
        try rig.makeLink("nowhere", to: "missing")
        let entries = try await rig.service.list(".").entries
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        #expect(byName["to-runs"]?.kind == .folder)
        #expect(byName["to-file"]?.kind == .file)
        #expect(byName["to-file"]?.size == 3)
        #expect(byName["nowhere"]?.kind == .other)
        #expect(["to-runs", "to-file", "nowhere"].allSatisfy { byName[$0]?.isLink == true })
        #expect(byName["runs"]?.isLink == false)
    }

    @Test("~ stands for the folder SFTP starts in, and a link's folder lists too")
    func tildeAndLinkedFolder() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.makeFolder("runs")
        try rig.write("abc", to: "runs/loss.png")
        try rig.makeLink("latest", to: "runs")
        #expect(try await rig.service.list("~").entries.map(\.name).sorted() == ["latest", "runs"])
        let runs = try await rig.service.list("~/runs")
        #expect(runs.entries.map(\.name) == ["loss.png"])
        let linked = try await rig.service.list("latest")
        #expect(linked.path == runs.path)
        #expect(linked.entries.map(\.name) == ["loss.png"])
    }

    @Test("A missing folder, a file and a locked folder are reported plainly, with the path as given")
    func reportsErrors() async throws {
        let rig = try await makeFileRig()
        try rig.write("abc", to: "a.txt")
        try rig.makeFolder("locked")
        let locked = rig.folder.appending(path: "locked").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
            Task { await rig.tearDown() }
        }
        await #expect(throws: FileError.notFound(path: "missing")) {
            try await rig.service.list("missing")
        }
        await #expect(throws: FileError.notAFolder(path: "a.txt")) {
            try await rig.service.list("a.txt")
        }
        await #expect(throws: FileError.permissionDenied(path: "locked")) {
            try await rig.service.list("locked")
        }
    }

    @Test("An upload arrives whole under its name, with the SHA-256 of its bytes and steady progress")
    func uploadsWhole() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        let bytes = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) })
        let local = try localFile(named: "tool.py", bytes: bytes)
        let reports = NIOLockedValueBox<[TransferProgress]>([])
        let result = try await rig.service.upload(local, to: "~") { progress in
            reports.withLockedValue { $0.append(progress) }
        }
        let home = try await rig.service.homeFolder()
        #expect(result == UploadResult(path: home + "/tool.py", size: Int64(bytes.count), sha256: sha256(bytes)))
        #expect(rig.contents(of: "tool.py") == bytes)
        #expect(try rig.names() == ["tool.py"])
        let seen = reports.withLockedValue { $0 }
        #expect(seen.first == TransferProgress(done: 0, total: Int64(bytes.count)))
        #expect(seen.last == TransferProgress(done: Int64(bytes.count), total: Int64(bytes.count)))
        #expect(seen.map(\.done) == seen.map(\.done).sorted())
        #expect(seen.count > 2)
    }

    @Test("An upload can go to another folder under another name, and an empty file uploads too")
    func uploadsElsewhere() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.makeFolder("runs")
        let local = try localFile(named: "draft.txt", bytes: Data())
        let result = try await rig.service.upload(local, to: "~/runs", as: "final.txt")
        #expect(result.path.hasSuffix("/runs/final.txt"))
        #expect(result.size == 0)
        #expect(result.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(rig.contents(of: "runs/final.txt") == Data())
        #expect(try rig.names(in: "runs") == ["final.txt"])
    }

    @Test("A file that has the name stays unless the upload replaces it")
    func keepsUnlessReplacing() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.write("old", to: "tool.py")
        let local = try localFile(named: "tool.py", bytes: Data("new".utf8))
        let home = try await rig.service.homeFolder()
        await #expect(throws: FileError.alreadyExists(path: home + "/tool.py")) {
            try await rig.service.upload(local, to: ".")
        }
        #expect(rig.contents(of: "tool.py") == Data("old".utf8))
        let result = try await rig.service.upload(local, to: ".", replacing: true)
        #expect(result.sha256 == sha256(Data("new".utf8)))
        #expect(rig.contents(of: "tool.py") == Data("new".utf8))
        #expect(try rig.names() == ["tool.py"])
    }

    @Test("An upload to a missing folder or a file is refused before any bytes go")
    func refusesBadFolders() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.write("abc", to: "a.txt")
        let local = try localFile(named: "tool.py", bytes: Data("print(1)".utf8))
        await #expect(throws: FileError.notFound(path: "missing")) {
            try await rig.service.upload(local, to: "missing")
        }
        await #expect(throws: FileError.notAFolder(path: "a.txt")) {
            try await rig.service.upload(local, to: "a.txt")
        }
        #expect(try rig.names() == ["a.txt"])
    }

    @Test("A download arrives whole, with the SHA-256 of its bytes and steady progress")
    func downloadsWhole() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        let bytes = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) })
        try bytes.write(to: rig.folder.appending(path: "loss.png"))
        let inbox = try localFolder()
        let reports = NIOLockedValueBox<[TransferProgress]>([])
        let result = try await rig.service.download("loss.png", into: inbox) { progress in
            reports.withLockedValue { $0.append(progress) }
        }
        #expect(result == DownloadResult(file: inbox.appending(path: "loss.png"), size: Int64(bytes.count), sha256: sha256(bytes)))
        #expect(try Data(contentsOf: result.file) == bytes)
        let seen = reports.withLockedValue { $0 }
        #expect(seen.first == TransferProgress(done: 0, total: Int64(bytes.count)))
        #expect(seen.last == TransferProgress(done: Int64(bytes.count), total: Int64(bytes.count)))
        #expect(seen.count > 2)
    }

    @Test("A link downloads the file it leads to under the link's name, and an empty file downloads too")
    func downloadsLinksAndEmptyFiles() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.makeFolder("runs")
        try rig.write("abc", to: "runs/loss.png")
        try rig.makeLink("latest.png", to: "runs/loss.png")
        try rig.write("", to: "empty.txt")
        let inbox = try localFolder()
        let linked = try await rig.service.download("~/latest.png", into: inbox)
        #expect(linked.file.lastPathComponent == "latest.png")
        #expect(try Data(contentsOf: linked.file) == Data("abc".utf8))
        let empty = try await rig.service.download("empty.txt", into: inbox)
        #expect(empty.size == 0)
        #expect(empty.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test("A folder or a missing path isn't downloaded, and nothing is left on the phone")
    func refusesNonFiles() async throws {
        let rig = try await makeFileRig()
        defer { Task { await rig.tearDown() } }
        try rig.makeFolder("runs")
        let inbox = try localFolder()
        await #expect(throws: FileError.notAFile(path: "runs")) {
            try await rig.service.download("runs", into: inbox)
        }
        await #expect(throws: FileError.notFound(path: "missing.png")) {
            try await rig.service.download("missing.png", into: inbox)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path(percentEncoded: false)).isEmpty)
    }
}
