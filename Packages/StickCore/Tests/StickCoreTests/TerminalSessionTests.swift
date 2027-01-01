import Foundation
import NIOConcurrencyHelpers
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func fixtureText(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// Starts a test server and a manager for it, with the server's host key pinned unless
/// `pin` is false.
private func makeRig(pin: Bool = true) async throws -> (server: TestSSHServer, manager: ConnectionManager) {
    let key = try KeyImporter.importKey(from: fixtureText("test_ed25519"))
    let clientKey = try #require(SSHPublicKey(line: key.file.publicKeyLine))
    let server = try await TestSSHServer.start(acceptedKey: clientKey, reply: { command in
        command == "hostname" ? (output: "test-node-01\n", exitStatus: 0) : (output: "", exitStatus: 127)
    })
    let keyStore = InMemoryKeyStore()
    try await keyStore.save(key, name: KeyVault.defaultName)
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "TerminalSessionTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    if pin {
        try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    }
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return (server, manager)
}

/// Follows a session's events in the background: what the shell printed, and how the
/// session ended.
private final class Follower: Sendable {
    private struct Seen: Sendable {
        var output: [UInt8] = []
        var ending: TerminalSession.Ending?
    }

    private let seen: NIOLockedValueBox<Seen>
    private let task: Task<Void, Never>

    init(_ session: TerminalSession) {
        let seen = NIOLockedValueBox(Seen())
        self.seen = seen
        task = Task {
            for await event in session.events {
                switch event {
                case .output(let bytes):
                    seen.withLockedValue { $0.output += bytes }
                case .ended(let ending):
                    seen.withLockedValue { $0.ending = ending }
                }
            }
        }
    }

    /// Everything the shell printed so far.
    var printed: String {
        String(decoding: seen.withLockedValue { $0.output }, as: UTF8.self)
    }

    /// How the session ended, once it has.
    var ending: TerminalSession.Ending? {
        seen.withLockedValue { $0.ending }
    }
}

/// Waits up to two seconds for `condition`, checking every 10 ms.
private func eventually(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<200 {
        if condition() {
            return true
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite("Terminal sessions")
struct TerminalSessionTests {
    @Test("A terminal asks for a PTY of its size and a UTF-8 locale, then starts a shell")
    func opensShell() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let session = try await rig.manager.openTerminal(size: TerminalSize(columns: 100, rows: 30))
        let follower = Follower(session)
        #expect(try await eventually { follower.printed.contains("$ ") })
        #expect(rig.server.terminals == ["xterm-256color 100x30"])
        #expect(rig.server.environment == ["LANG=en_US.UTF-8"])
        #expect(rig.server.shellCount == 1)
        session.close()
    }

    @Test("Typed bytes reach the shell, and what it prints comes back")
    func typing() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let session = try await rig.manager.openTerminal(size: .standard)
        let follower = Follower(session)
        #expect(try await eventually { follower.printed.contains("$ ") })
        session.write(Array("echo hi\r".utf8))
        #expect(try await eventually { follower.printed.contains("echo hi\r\n$ ") })
        #expect(String(decoding: rig.server.typed, as: UTF8.self) == "echo hi\r")
        session.close()
    }

    @Test("A new size reaches the server as a window change")
    func resizes() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let session = try await rig.manager.openTerminal(size: .standard)
        let follower = Follower(session)
        #expect(try await eventually { follower.printed.contains("$ ") })
        session.resize(to: TerminalSize(columns: 120, rows: 40))
        #expect(try await eventually { rig.server.windowChanges == ["120x40"] })
        session.close()
    }

    @Test("exit ends the session, with the shell's exit status when it isn't 0, and blocks still run")
    func exits() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let cases: [(line: String, ending: TerminalSession.Ending)] = [
            ("exit", .exited(status: nil)),
            ("exit 3", .exited(status: 3)),
        ]
        for (line, ending) in cases {
            let session = try await rig.manager.openTerminal(size: .standard)
            let follower = Follower(session)
            #expect(try await eventually { follower.printed.contains("$ ") })
            session.write(Array((line + "\r").utf8))
            #expect(try await eventually { follower.ending != nil })
            #expect(follower.ending == ending)
            #expect(follower.printed.contains("logout"))
        }
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        #expect(rig.server.connectionCount == 1)
    }

    @Test("Closing a session ends it, and blocks still run on the same connection")
    func closes() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let session = try await rig.manager.openTerminal(size: .standard)
        let follower = Follower(session)
        #expect(try await eventually { follower.printed.contains("$ ") })
        session.close()
        #expect(try await eventually { follower.ending != nil })
        #expect(follower.ending == .closed)
        let output = try await rig.manager.run("hostname")
        #expect(output == "test-node-01\n")
        #expect(rig.server.connectionCount == 1)
    }

    @Test("A dropped connection ends the session, and says so")
    func dropped() async throws {
        let rig = try await makeRig()
        defer { Task { await rig.server.stop() } }
        let session = try await rig.manager.openTerminal(size: .standard)
        let follower = Follower(session)
        #expect(try await eventually { follower.printed.contains("$ ") })
        await rig.server.dropConnections()
        #expect(try await eventually { follower.ending != nil })
        #expect(follower.ending == .dropped(host: "127.0.0.1"))
    }

    @Test("A first connection stops at the host key, and no shell starts")
    func firstConnectionStops() async throws {
        let rig = try await makeRig(pin: false)
        defer { Task { await rig.server.stop() } }
        await #expect(throws: HostKeyError.self) {
            _ = try await rig.manager.openTerminal(size: .standard)
        }
        #expect(rig.server.shellCount == 0)
    }

    @Test("A size is at least one column and one row")
    func sizeLimits() {
        #expect(TerminalSize(columns: 0, rows: -3) == TerminalSize(columns: 1, rows: 1))
        #expect(TerminalSize(columns: 132, rows: 43).columns == 132)
        #expect(TerminalSize(columns: 132, rows: 43).rows == 43)
        #expect(TerminalSize(columns: 1_000_000, rows: 5).columns == 10_000)
    }

    @Test("Each ending's message is one paragraph of whole sentences")
    func messages() {
        let host = "cluster.example.edu"
        let endings: [TerminalSession.Ending] = [
            .exited(status: nil),
            .exited(status: 2),
            .closed,
            .refused(host: host),
            .dropped(host: host),
        ]
        for ending in endings {
            #expect(!ending.message.contains("\n"))
            #expect(!ending.message.contains("  "))
            #expect(ending.message.hasSuffix("."))
        }
        #expect(TerminalSession.Ending.exited(status: 2).message.contains("2"))
        #expect(TerminalSession.Ending.dropped(host: host).message.contains(host))
    }
}
