import Foundation
import StickCore
import Testing
@testable import Stick

/// A run's events, ready to follow.
private func events(_ list: [RunEvent]) -> AsyncStream<RunEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: RunEvent.self)
    for event in list {
        continuation.yield(event)
    }
    continuation.finish()
    return stream
}

@MainActor
@Suite("Runs")
struct RunModelTests {
    @Test("Both kinds of output show in the order they came, and the exit status is kept")
    func outputAndStatus() async {
        let run = RunModel()
        run.setBlock("echo a")
        await run.follow(events([
            .started(processGroup: 4242),
            .output(Array("a\n".utf8)),
            .errorOutput(Array("b\n".utf8)),
            .output(Array("c\n".utf8)),
            .finished(exitStatus: 0),
        ]))
        #expect(run.output == "a\nb\nc\n")
        #expect(run.processGroup == 4242)
        #expect(run.phase == .finished(exitStatus: 0))
        #expect(!run.isActive)
    }

    @Test("A character split across two pieces of output shows whole")
    func splitCharacter() async {
        let run = RunModel()
        await run.follow(events([.output([0xC3]), .output([0xA9, 0x0A]), .finished(exitStatus: 0)]))
        #expect(run.output == "é\n")
    }

    @Test("An ending without a status keeps its reason")
    func endedWithoutStatus() async {
        let run = RunModel()
        let dropped = ConnectionError.disconnected(host: "cluster.example.edu")
        await run.follow(events([.output(Array("partial".utf8)), .endedWithoutStatus(reason: dropped)]))
        #expect(run.output == "partial")
        #expect(run.phase == .endedWithoutStatus(reason: dropped.message))
    }

    @Test("Pasting a new block clears the last run")
    func newBlockClears() async {
        let run = RunModel()
        await run.follow(events([.output(Array("old\n".utf8)), .finished(exitStatus: 1)]))
        run.setBlock("echo new")
        #expect(run.block == "echo new")
        #expect(run.output.isEmpty)
        #expect(run.phase == .idle)
    }

    @Test("An empty block doesn't start, and says why")
    func emptyBlock() async {
        let hostKeys = HostKeyStore(fileURL: URL.temporaryDirectory
            .appending(path: "RunModelTests-" + UUID().uuidString)
            .appending(path: "known_hosts.json"))
        let connection = ConnectionManager(
            profile: ConnectionProfile(host: "cluster.example.edu", username: "testuser"),
            vault: KeyVault(store: InMemoryKeyStore()),
            hostKeys: hostKeys
        )
        let run = RunModel()
        run.setBlock("  \n")
        await run.run(on: connection)
        #expect(run.phase == .couldNotStart(message: BlockError.empty.message))
    }

    @Test("A pasted block with curly quotes is flagged, and its fences can be taken off")
    func pasteChecks() {
        let run = RunModel()
        run.setBlock("```bash\necho “hi”\n```\n")
        #expect(run.issues == [.curlyQuotes(count: 2), .codeFences])
        run.removeFences()
        #expect(run.block == "echo “hi”\n")
        #expect(run.issues == [.curlyQuotes(count: 2)])
    }

    @Test("Fixing line endings turns Windows ones into plain line breaks")
    func lineEndingsFixed() {
        let run = RunModel()
        run.setBlock("echo a\r\necho b\r\n")
        run.fixLineEndings()
        #expect(run.block == "echo a\necho b\n")
        #expect(run.issues.isEmpty)
    }

    @Test("The bytes of a character still arriving are held back, and whole ones aren't")
    func wholeCharacters() {
        #expect(RunModel.wholeCharacterEnd(of: Array("ab".utf8)) == 2)
        #expect(RunModel.wholeCharacterEnd(of: Array("é".utf8)) == 2)
        #expect(RunModel.wholeCharacterEnd(of: [0x61, 0xC3]) == 1)
        #expect(RunModel.wholeCharacterEnd(of: [0x61, 0xE2, 0x80]) == 1)
        #expect(RunModel.wholeCharacterEnd(of: []) == 0)
    }
}
