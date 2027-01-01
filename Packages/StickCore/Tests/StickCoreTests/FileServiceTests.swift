import Foundation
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
}
