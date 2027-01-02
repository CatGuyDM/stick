import Foundation
import StickCore
import Testing

/// Reads a throwaway key from Fixtures/Keys.
private func keyFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Keys"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// Reads one command's output from Fixtures/Slurm, captured on a cluster.
private func slurmFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures/Slurm"))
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

/// The script inside a block's command, decoded again.
private func script(in command: String) -> String? {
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
    let key = try KeyImporter.importKey(from: keyFixture("test_ed25519"))
    let clientKey = try #require(SSHPublicKey(line: key.file.publicKeyLine))
    let server = try await TestSSHServer.start(acceptedKey: clientKey, answer: answer)
    let keyStore = InMemoryKeyStore()
    try await keyStore.save(key, name: KeyVault.defaultName)
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "SlurmConnectionTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    try await hostKeys.pin(server.hostKey, host: "127.0.0.1", port: server.port)
    let profile = ConnectionProfile(host: "127.0.0.1", port: server.port, username: "testuser")
    let manager = ConnectionManager(profile: profile, vault: KeyVault(store: keyStore), hostKeys: hostKeys)
    return (server, manager)
}

@Suite("Asking Slurm over SSH")
struct SlurmConnectionTests {
    @Test("squeue runs through the block wrapper, and its jobs come back")
    func queueOverSSH() async throws {
        let output = try slurmFixture("squeue")
        let rig = try await makeRig { command in
            let tag = token(in: command)
            let known = script(in: command) == Squeue.command
            return .init(
                output: known ? output : "",
                errors: "\(tag) pgid 4242\n\(tag) exit \(known ? 0 : 2)\n",
                exitStatus: known ? 0 : 2
            )
        }
        defer { Task { await rig.server.stop() } }
        let jobs = try await SlurmService(runner: rig.manager).queue()
        #expect(jobs.count == 10)
        #expect(jobs.first?.name == "train1")
    }

    @Test("scontrol's error for an ended job comes back from the server as a job Slurm let go")
    func goneOverSSH() async throws {
        let errors = try slurmFixture("scontrol-gone")
        let rig = try await makeRig { command in
            let tag = token(in: command)
            return .init(errors: "\(tag) pgid 4242\n" + errors + "\(tag) exit 1\n", exitStatus: 1)
        }
        defer { Task { await rig.server.stop() } }
        await #expect(throws: SlurmError.jobGone(jobID: "42194824")) {
            try await SlurmService(runner: rig.manager).detail(jobID: "42194824")
        }
    }
}
