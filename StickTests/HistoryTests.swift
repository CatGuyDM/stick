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

/// A model over memory and throwaway files: never the app's own Keychain, settings,
/// host keys or history.
@MainActor
private func makeModel() throws -> AppModel {
    let folder = URL.temporaryDirectory.appending(path: "HistoryTests-" + UUID().uuidString)
    let defaults = try #require(UserDefaults(suiteName: "HistoryTests-" + UUID().uuidString))
    return AppModel(
        store: InMemoryKeyStore(),
        hostKeys: HostKeyStore(fileURL: folder.appending(path: "known_hosts.json")),
        history: HistoryStore(folder: folder.appending(path: "History")),
        defaults: defaults
    )
}

@MainActor
@Suite("History in the app")
struct HistoryTests {
    @Test("A finished run becomes a record with its block, output and status")
    func recordFromRun() async {
        let run = RunModel()
        run.setBlock("echo hi")
        await run.follow(events([.output(Array("hi\n".utf8)), .finished(exitStatus: 0)]))
        let record = run.record(host: "cluster.example.edu")
        #expect(record?.block == "echo hi")
        #expect(record?.output == "hi\n")
        #expect(record?.exitStatus == 0)
        #expect(record?.host == "cluster.example.edu")
    }

    @Test("A run that hasn't ended has no record")
    func noRecordBeforeEnd() {
        let run = RunModel()
        run.setBlock("echo hi")
        #expect(run.record(host: "cluster.example.edu") == nil)
    }

    @Test("The model lists saved runs, deletes one and clears the rest")
    func listDeleteClear() async throws {
        let model = try makeModel()
        let first = RunRecord(host: "h", block: "echo 1", output: "1\n", exitStatus: 0, startedAt: .now, endedAt: .now)
        let second = RunRecord(
            host: "h", block: "echo 2", output: "2\n", exitStatus: 1,
            startedAt: .now, endedAt: .now.addingTimeInterval(1)
        )
        try await model.history.save(first)
        try await model.history.save(second)
        await model.loadHistory()
        #expect(model.records.map(\.block) == ["echo 2", "echo 1"])
        await model.deleteRecord(second)
        #expect(model.records.map(\.block) == ["echo 1"])
        await model.clearHistory()
        #expect(model.records.isEmpty)
    }
}
