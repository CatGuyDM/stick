import Foundation
import StickCore
import Testing
@testable import Stick

/// A stand-in for the terminal view: it keeps what it was given.
@MainActor
private final class RecordingDisplay: TerminalDisplay {
    var drawn: [UInt8] = []
    var texts: [String] = []
    var pasted: [String] = []

    func feed(byteArray: ArraySlice<UInt8>) {
        drawn += byteArray
    }

    func feed(text: String) {
        texts.append(text)
    }

    func pasteText(_ text: String) {
        pasted.append(text)
    }
}

/// A session's events, ready to follow.
private func events(_ list: [TerminalSession.Event]) -> AsyncStream<TerminalSession.Event> {
    let (stream, continuation) = AsyncStream.makeStream(of: TerminalSession.Event.self)
    for event in list {
        continuation.yield(event)
    }
    continuation.finish()
    return stream
}

/// A connection that can never open a shell: no key is saved, so it fails before it
/// touches the network.
private func keylessConnection() -> ConnectionManager {
    let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
        .appending(path: "TerminalModelTests-" + UUID().uuidString)
        .appending(path: "known_hosts.json"))
    return ConnectionManager(
        profile: ConnectionProfile(host: "cluster.example.edu", username: "testuser"),
        vault: KeyVault(store: InMemoryKeyStore()),
        hostKeys: hostKeys
    )
}

/// The public half of a throwaway key, standing in for a host key.
private let testHostKeyLine =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDVcq0ug9vRifcyclQbCuaGZ7XNOrhli/49X4ZTziIEC testuser@example"

/// Waits up to two seconds for the terminal to leave `.opening`.
@MainActor
private func waitWhileOpening(_ terminal: TerminalModel) async throws {
    for _ in 0..<200 where terminal.phase == .opening {
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Suite("Terminal")
struct TerminalModelTests {
    @Test("The shell's output is drawn in order, and how it ended is kept")
    func outputAndEnding() async {
        let terminal = TerminalModel()
        let display = RecordingDisplay()
        terminal.display = display
        await terminal.follow(events([
            .output(Array("$ ".utf8)),
            .output(Array("ls\r\n".utf8)),
            .ended(.exited(status: 3)),
        ]))
        #expect(String(decoding: display.drawn, as: UTF8.self) == "$ ls\r\n")
        #expect(terminal.phase == .ended(message: TerminalSession.Ending.exited(status: 3).message))
        #expect(!terminal.isActive)
    }

    @Test("Without a key, the shell doesn't open, and the screen says why")
    func noKey() async {
        let terminal = TerminalModel()
        await terminal.run(on: keylessConnection())
        guard case .couldNotOpen(let message) = terminal.phase else {
            Issue.record("Expected couldNotOpen, got \(terminal.phase)")
            return
        }
        #expect(!message.isEmpty)
        #expect(!terminal.isActive)
    }

    @Test("A shell after an earlier one starts on a reset terminal, and clears the title")
    func newShellResets() async throws {
        let terminal = TerminalModel()
        let display = RecordingDisplay()
        terminal.display = display
        terminal.setTitle("testuser@login: ~")
        terminal.open(on: keylessConnection())
        #expect(terminal.phase == .opening)
        #expect(terminal.title.isEmpty)
        #expect(display.texts.isEmpty)
        try await waitWhileOpening(terminal)
        #expect(!terminal.isActive)
        terminal.open(on: keylessConnection())
        #expect(display.texts == [TerminalModel.reset])
        try await waitWhileOpening(terminal)
    }

    @Test("Paste does nothing until a shell is open")
    func pasteWaitsForShell() {
        let terminal = TerminalModel()
        let display = RecordingDisplay()
        terminal.display = display
        terminal.paste("squeue -u $USER")
        #expect(display.pasted.isEmpty)
    }

    @Test("The view's size is kept for the next shell, at least one column and one row")
    func keepsSize() {
        let terminal = TerminalModel()
        #expect(terminal.size == .standard)
        terminal.resize(columns: 100, rows: 30)
        #expect(terminal.size == TerminalSize(columns: 100, rows: 30))
        terminal.resize(columns: 0, rows: 0)
        #expect(terminal.size == TerminalSize(columns: 1, rows: 1))
    }

    @Test("Host key problems send the user to the Connection screen; others explain themselves")
    func messages() throws {
        let key = try #require(SSHPublicKey(line: testHostKeyLine))
        let first = HostKeyError.firstConnection(host: "cluster.example.edu", port: 22, presented: key)
        #expect(TerminalModel.message(for: first).contains("Open Connection"))
        let timedOut = ConnectionError.timedOut(host: "cluster.example.edu")
        #expect(TerminalModel.message(for: timedOut) == timedOut.message)
    }
}
