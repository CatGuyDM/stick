import Foundation
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func fixtureText(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// The run's token inside a block's command: the 16 hex digits after the `printf` of
/// Stick's first line.
private func token(in command: String) -> String {
    guard let range = command.range(of: "printf \"%s pgid %s\\n\" ") else {
        return ""
    }
    return String(command[range.upperBound...].prefix(16))
}

/// The block inside a command, decoded again.
private func block(in command: String) -> String? {
    guard let start = command.range(of: "printf %s "),
          let end = command.range(of: " | base64 -d"),
          let data = Data(base64Encoded: String(command[start.upperBound..<end.lowerBound]))
    else {
        return nil
    }
    return String(decoding: data, as: UTF8.self)
}

/// Starts a test server that answers with `answer`, and a manager for it with the
/// server's host key pinned.
private func makeRig(
    answer: @escaping @Sendable (String) -> TestSSHServer.Answer
) async throws -> (server: TestSSHServer, manager: ConnectionManager) {
    let key = try KeyImporter.importKey(from: fixtureText("test_ed25519"))
    let clientKey = try #require(SSHPublicKey(line: key.file.publicKeyLine))
    let server = try await TestSSHServer.start(acceptedKey: clientKey, answer: answer)
    let keyStore = InMemoryKeyStore()
    try await keyStore.save(key, name: KeyVault.defaultName)
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "BlockRunTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return (server, manager)
}

/// Every event of a run, in order.
private func collect(_ events: AsyncStream<RunEvent>) async -> [RunEvent] {
    var all: [RunEvent] = []
    for await event in events {
        all.append(event)
    }
    return all
}

/// What a run printed to standard output, or to standard error with `errors`.
private func printed(_ events: [RunEvent], errors: Bool = false) -> String {
    var bytes: [UInt8] = []
    for event in events {
        switch event {
        case .output(let chunk) where !errors:
            bytes += chunk
        case .errorOutput(let chunk) where errors:
            bytes += chunk
        default:
            break
        }
    }
    return String(decoding: bytes, as: UTF8.self)
}

@Suite("Running blocks")
struct BlockRunTests {
    @Test("A block's output streams, and its exit status comes from the block's last line")
    func streamsAndFinishes() async throws {
        let rig = try await makeRig { command in
            let tag = token(in: command)
            return .init(output: "hello\n", errors: "\(tag) pgid 4242\nwarning\n\(tag) exit 0\n", exitStatus: 0)
        }
        defer { Task { await rig.server.stop() } }
        let run = try await rig.manager.runBlock("echo hello")
        let events = await collect(run)
        #expect(printed(events) == "hello\n")
        #expect(printed(events, errors: true) == "warning\n")
        #expect(events.contains(.started(processGroup: 4242)))
        #expect(events.last == .finished(exitStatus: 0))
    }

    @Test("A non-zero exit status is the block's status, not an error")
    func nonZeroStatus() async throws {
        let rig = try await makeRig { command in
            let tag = token(in: command)
            return .init(errors: "\(tag) pgid 4242\nboom\n\(tag) exit 3\n", exitStatus: 3)
        }
        defer { Task { await rig.server.stop() } }
        let run = try await rig.manager.runBlock("false")
        let events = await collect(run)
        #expect(printed(events, errors: true) == "boom\n")
        #expect(events.last == .finished(exitStatus: 3))
    }

    @Test("Output that ends without the block's last line reports no status")
    func noStatus() async throws {
        let rig = try await makeRig { command in
            .init(output: "partial", errors: "\(token(in: command)) pgid 4242\n", exitStatus: nil)
        }
        defer { Task { await rig.server.stop() } }
        let run = try await rig.manager.runBlock("sleep 100")
        let events = await collect(run)
        #expect(printed(events) == "partial")
        #expect(events.last == .endedWithoutStatus(reason: nil))
    }

    @Test("A dropped connection ends the run without a status, and says the connection dropped")
    func droppedConnection() async throws {
        let rig = try await makeRig { command in
            .init(
                output: "working\n",
                errors: "\(token(in: command)) pgid 4242\n",
                exitStatus: nil,
                keepsRunning: true
            )
        }
        defer { Task { await rig.server.stop() } }
        let run = try await rig.manager.runBlock("sleep 100")
        var events: [RunEvent] = []
        var dropped = false
        for await event in run {
            events.append(event)
            if !dropped, printed(events).contains("working") {
                dropped = true
                await rig.server.dropConnections()
            }
        }
        #expect(dropped)
        #expect(events.last == .endedWithoutStatus(reason: .disconnected(host: "127.0.0.1")))
    }

    @Test("The server receives one command, with the block inside byte for byte")
    func oneCommand() async throws {
        let rig = try await makeRig { command in
            .init(errors: "\(token(in: command)) exit 0\n")
        }
        defer { Task { await rig.server.stop() } }
        let pasted = "( set -e\necho \"it's $HOME\"\n)"
        let run = try await rig.manager.runBlock(pasted)
        let events = await collect(run)
        #expect(events.last == .finished(exitStatus: 0))
        #expect(rig.server.commands.count == 1)
        #expect(rig.server.commands.first.flatMap(block(in:)) == pasted)
    }

    @Test("An empty block is refused before anything connects")
    func emptyRefused() async throws {
        let rig = try await makeRig { _ in .init() }
        defer { Task { await rig.server.stop() } }
        await #expect(throws: BlockError.empty) {
            _ = try await rig.manager.runBlock("  \n")
        }
        #expect(rig.server.connectionCount == 0)
    }
}
