import Foundation
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func fixtureText(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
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
        .appending(path: "StopTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return (server, manager)
}

/// A stand-in for a block's process group: it records the signals it gets, ends after
/// one of them, and can turn out to be gone at one of them.
private actor FakeGroup {
    private(set) var received: [StopSignal] = []
    private let endsAfter: StopSignal?
    private let goneAt: StopSignal?

    init(endsAfter: StopSignal? = nil, goneAt: StopSignal? = nil) {
        self.endsAfter = endsAfter
        self.goneAt = goneAt
    }

    func take(_ signal: StopSignal) -> Bool {
        received.append(signal)
        return signal != goneAt
    }

    func hasEnded() -> Bool {
        guard let endsAfter else {
            return false
        }
        return received.contains(endsAfter)
    }
}

/// Runs Stop's escalation against `group`, with a short grace so the tests run fast.
private func stop(_ group: FakeGroup) async throws -> StopOutcome {
    try await StopSequence.run(grace: .milliseconds(100), hasEnded: { await group.hasEnded() }) { signal in
        await group.take(signal)
    }
}

@Suite("Stopping blocks")
struct StopTests {
    @Test("INT is enough when the block ends after it")
    func interruptIsEnough() async throws {
        let group = FakeGroup(endsAfter: .interrupt)
        #expect(try await stop(group) == .stopped(by: .interrupt))
        #expect(await group.received == [.interrupt])
    }

    @Test("While the block runs on, Stop moves to TERM, then KILL")
    func escalates() async throws {
        let group = FakeGroup(endsAfter: .kill)
        #expect(try await stop(group) == .stopped(by: .kill))
        #expect(await group.received == [.interrupt, .terminate, .kill])
    }

    @Test("A block that outlives KILL is reported as still running")
    func outlivesKill() async throws {
        let group = FakeGroup()
        #expect(try await stop(group) == .stillRunning)
        #expect(await group.received == StopSignal.allCases)
    }

    @Test("A block whose group is already gone gets nothing after the first try")
    func alreadyGone() async throws {
        let group = FakeGroup(goneAt: .interrupt)
        #expect(try await stop(group) == .alreadyEnded)
        #expect(await group.received == [.interrupt])
    }

    @Test("A group gone by TERM means INT stopped it, even before the events say so")
    func goneByTerminate() async throws {
        let group = FakeGroup(goneAt: .terminate)
        #expect(try await stop(group) == .stopped(by: .interrupt))
        #expect(await group.received == [.interrupt, .terminate])
    }

    @Test("A signal goes to the whole process group, through bash's kill")
    func sendsKill() async throws {
        let rig = try await makeRig { _ in .init() }
        defer { Task { await rig.server.stop() } }
        let sent = try await rig.manager.send(.interrupt, toProcessGroup: 4242)
        #expect(sent)
        #expect(rig.server.commands == ["bash -c 'kill -INT -- -4242'"])
    }

    @Test("A group that's gone is reported as not signalled")
    func goneGroup() async throws {
        let rig = try await makeRig { _ in
            .init(errors: "bash: line 1: kill: (-4242) - No such process\n", exitStatus: 1)
        }
        defer { Task { await rig.server.stop() } }
        let sent = try await rig.manager.send(.terminate, toProcessGroup: 4242)
        #expect(!sent)
    }

    @Test("Group 0 or 1 is never signalled, since that would reach far more than the block")
    func unsafeGroupRefused() async throws {
        let rig = try await makeRig { _ in .init() }
        defer { Task { await rig.server.stop() } }
        let first = try await rig.manager.send(.kill, toProcessGroup: 1)
        let second = try await rig.manager.send(.kill, toProcessGroup: 0)
        #expect(!first)
        #expect(!second)
        #expect(rig.server.commands.isEmpty)
    }
}
