import Foundation
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func fixtureText(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// What the test server answers.
private let replies: TestSSHServer.Reply = { command in
    switch command {
    case "hostname": ("test-node-01\n", 0)
    case "false": ("", 1)
    default: ("", 127)
    }
}

/// A test server, and a manager that connects to it with the plain test key.
private struct Rig {
    let server: TestSSHServer
    let manager: ConnectionManager
    let hostKeys: HostKeyStore
    let keyStore: InMemoryKeyStore
}

/// Starts a server and a manager for it. The server's host key is pinned unless `pin`
/// is false. The server lets in the test key, or `acceptedKey` instead.
private func makeRig(pin: Bool = true, acceptedKey: SSHPublicKey? = nil) async throws -> Rig {
    let key = try KeyImporter.importKey(from: fixtureText("test_ed25519"))
    let clientKey = try #require(SSHPublicKey(line: key.file.publicKeyLine))
    let server = try await TestSSHServer.start(acceptedKey: acceptedKey ?? clientKey, reply: replies)
    let keyStore = InMemoryKeyStore()
    try await keyStore.save(key, name: KeyVault.defaultName)
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "ConnectionTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    if pin {
        try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    }
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return Rig(server: server, manager: manager, hostKeys: hostKeys, keyStore: keyStore)
}

/// Another key's public half, standing in for a key that isn't the right one.
private func otherKey() throws -> SSHPublicKey {
    let file = try OpenSSHKeyFile(text: fixtureText("test_ed25519_passphrase"))
    return try #require(SSHPublicKey(line: file.publicKeyLine))
}

@Suite("Connections")
struct ConnectionTests {
    @Test("A first connection stops at the host key, and nothing runs")
    func firstConnectionStops() async throws {
        let rig = try await makeRig(pin: false)
        defer { Task { await rig.server.stop() } }
        let expected = HostKeyError.firstConnection(host: "127.0.0.1", port: rig.server.port, presented: rig.server.hostKey)
        await #expect(throws: expected) {
            try await rig.manager.run("hostname")
        }
        #expect(rig.server.commands.isEmpty)
    }

    @Test("Trusting the shown key lets the command run, with one Face ID prompt in all")
    func trustThenRun() async throws {
        let rig = try await makeRig(pin: false)
        defer { Task { await rig.server.stop() } }
        do {
            _ = try await rig.manager.run("hostname")
            Issue.record("The first connection should have asked about the host key")
        } catch let HostKeyError.firstConnection(host, port, presented) {
            try await rig.hostKeys.pin(presented, host: host, port: port)
        }
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        #expect(rig.server.commands == ["hostname"])
        let asks = await rig.keyStore.unlockCount
        #expect(asks == 1)
    }

    @Test("With the host key pinned, a command runs and returns its output")
    func pinnedRuns() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        let connected = await rig.manager.isConnected
        #expect(connected)
    }

    @Test("A changed host key is refused, and nothing runs")
    func changedKeyRefused() async throws {
        let rig = try await makeRig(pin: false)
        defer { Task { await rig.server.stop() } }
        try await rig.hostKeys.pin(otherKey(), host: "127.0.0.1", port: rig.server.port)
        let found = try await rig.hostKeys.pinnedKey(host: "127.0.0.1", port: rig.server.port)
        let pinned = try #require(found)
        await #expect(throws: HostKeyError.changedKey(pinned: pinned, presented: rig.server.hostKey)) {
            try await rig.manager.run("hostname")
        }
        #expect(rig.server.commands.isEmpty)
    }

    @Test("A key the server doesn't accept is reported plainly")
    func keyRefused() async throws {
        let rig = try await makeRig(acceptedKey: otherKey())
        defer { Task { await rig.server.stop() } }
        await #expect(throws: ConnectionError.keyRefused(username: "testuser", host: "127.0.0.1")) {
            try await rig.manager.run("hostname")
        }
    }

    @Test("A non-zero exit status is reported")
    func exitStatus() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        await #expect(throws: ConnectionError.commandFailed(exitCode: 1)) {
            try await rig.manager.run("false")
        }
    }

    @Test("After a dropped connection, the next command reconnects without asking for Face ID again")
    func reconnects() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        _ = try await rig.manager.run("hostname")
        await rig.server.dropConnections()
        var waited = 0
        while waited < 200, await rig.manager.isConnected {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        #expect(rig.server.connectionCount == 2)
        let asks = await rig.keyStore.unlockCount
        #expect(asks == 1)
    }

    @Test("Two commands at once share one connection")
    func shareConnection() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        async let first = rig.manager.run("hostname")
        async let second = rig.manager.run("hostname")
        let outputs = try await [first, second]
        #expect(outputs == ["test-node-01\n", "test-node-01\n"])
        #expect(rig.server.connectionCount == 1)
    }

    @Test("A port with nothing listening is reported as unreachable")
    func unreachable() async throws {
        let rig = try await makeRig()
        await rig.server.stop()
        let error = await #expect(throws: ConnectionError.self) {
            try await rig.manager.run("hostname")
        }
        guard case .unreachable(let host, _)? = error else {
            Issue.record("Expected unreachable, got \(String(describing: error))")
            return
        }
        #expect(host == "127.0.0.1")
    }

    @Test("A server that won't start SFTP is reported plainly, and the session stays usable")
    func noSFTP() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        await #expect(throws: ConnectionError.noSFTP(host: "127.0.0.1")) {
            try await FileService(connection: rig.manager).homeFolder()
        }
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        #expect(rig.server.connectionCount == 1)
    }

    @Test("Disconnecting closes the session, and the next command opens a new one")
    func disconnectThenRun() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        _ = try await rig.manager.run("hostname")
        await rig.manager.disconnect()
        let connected = await rig.manager.isConnected
        #expect(!connected)
        _ = try await rig.manager.run("hostname")
        #expect(rig.server.connectionCount == 2)
    }
}

@Suite("Connection profiles and messages")
struct ConnectionProfileTests {
    @Test("A profile needs a host, a username and a port from 1 to 65535")
    func completeness() {
        #expect(ConnectionProfile(host: "cluster.example.edu", username: "testuser").isComplete)
        #expect(!ConnectionProfile(host: " ", username: "testuser").isComplete)
        #expect(!ConnectionProfile(host: "cluster.example.edu", username: "").isComplete)
        #expect(!ConnectionProfile(host: "cluster.example.edu", port: 0, username: "testuser").isComplete)
        #expect(!ConnectionProfile(host: "cluster.example.edu", port: 65536, username: "testuser").isComplete)
    }

    @Test("Files go through the files host, with the profile's port and username")
    func filesHost() {
        let profile = ConnectionProfile(
            host: "login.cluster.example.edu",
            port: 2222,
            username: "testuser",
            filesHost: " xfer.cluster.example.edu "
        )
        #expect(profile.separateFilesHost == "xfer.cluster.example.edu")
        #expect(profile.filesProfile == ConnectionProfile(host: "xfer.cluster.example.edu", port: 2222, username: "testuser"))
    }

    @Test("A blank files host, or the login host again, means files go through the login host")
    func noFilesHost() {
        for filesHost in [nil, "", "   ", "LOGIN.cluster.example.edu", "login.cluster.example.edu."] {
            let profile = ConnectionProfile(host: "login.cluster.example.edu", username: "testuser", filesHost: filesHost)
            #expect(profile.separateFilesHost == nil)
            #expect(profile.filesProfile == ConnectionProfile(host: "login.cluster.example.edu", username: "testuser"))
        }
    }

    @Test("A profile saved before files hosts existed still loads")
    func oldProfileLoads() throws {
        let saved = Data(#"{"host":"login.cluster.example.edu","port":22,"username":"testuser"}"#.utf8)
        let profile = try JSONDecoder().decode(ConnectionProfile.self, from: saved)
        #expect(profile == ConnectionProfile(host: "login.cluster.example.edu", username: "testuser"))
        #expect(profile.filesHost == nil)
    }

    @Test("Each connection message is one paragraph of whole sentences")
    func messages() {
        let host = "cluster.example.edu"
        let errors: [ConnectionError] = [
            .keyRefused(username: "testuser", host: host),
            .timedOut(host: host),
            .unreachable(host: host, detail: "connection refused"),
            .disconnected(host: host),
            .commandRefused(host: host),
            .noSFTP(host: host),
            .uncheckableHostKey(host: host),
            .commandFailed(exitCode: 2),
        ]
        for error in errors {
            #expect(!error.message.contains("\n"))
            #expect(!error.message.contains("  "))
            #expect(error.message.hasSuffix("."))
        }
        #expect(errors.dropLast().allSatisfy { $0.message.contains(host) })
    }
}
