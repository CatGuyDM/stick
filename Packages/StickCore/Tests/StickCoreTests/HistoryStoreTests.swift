import Foundation
import StickCore
import Testing

/// A new, empty folder for one test.
private func temporaryFolder() -> URL {
    URL.temporaryDirectory.appending(path: "HistoryStoreTests-" + UUID().uuidString)
}

/// A run that ended `seconds` after 1970 began.
private func record(
    _ block: String,
    endedAt seconds: TimeInterval,
    exitStatus: Int? = 0,
    output: String = "out\n"
) -> RunRecord {
    RunRecord(
        host: "cluster.example.edu",
        block: block,
        output: output,
        exitStatus: exitStatus,
        startedAt: Date(timeIntervalSince1970: seconds - 5),
        endedAt: Date(timeIntervalSince1970: seconds)
    )
}

@Suite("Run history")
struct HistoryStoreTests {
    @Test("Saved runs come back newest first, as they were saved")
    func saveAndLoad() async throws {
        let store = HistoryStore(folder: temporaryFolder())
        let older = record("echo one", endedAt: 1_000)
        let newer = record("echo two", endedAt: 2_000, exitStatus: nil)
        try await store.save(older)
        try await store.save(newer)
        #expect(try await store.records() == [newer, older])
    }

    @Test("Only the newest runs up to the limit are kept")
    func limit() async throws {
        let store = HistoryStore(folder: temporaryFolder(), limit: 3)
        for index in 1...5 {
            try await store.save(record("echo \(index)", endedAt: TimeInterval(index * 100)))
        }
        let blocks = try await store.records().map(\.block)
        #expect(blocks == ["echo 5", "echo 4", "echo 3"])
    }

    @Test("One run can be deleted, or all of them")
    func delete() async throws {
        let store = HistoryStore(folder: temporaryFolder())
        let first = record("echo one", endedAt: 1_000)
        let second = record("echo two", endedAt: 2_000)
        try await store.save(first)
        try await store.save(second)
        try await store.delete(id: first.id)
        #expect(try await store.records() == [second])
        try await store.deleteAll()
        #expect(try await store.records().isEmpty)
    }

    @Test("A history nothing was saved to is empty")
    func empty() async throws {
        #expect(try await HistoryStore(folder: temporaryFolder()).records().isEmpty)
    }

    @Test("A very long output keeps its end")
    func longOutput() async throws {
        let store = HistoryStore(folder: temporaryFolder())
        let long = String(repeating: "x", count: HistoryStore.maximumOutputSize) + "THE END\n"
        try await store.save(record("cat big.log", endedAt: 1_000, output: long))
        let saved = try #require(try await store.records().first)
        #expect(saved.output.hasPrefix("[Only the last 1 MB"))
        #expect(saved.output.hasSuffix("THE END\n"))
        #expect(saved.output.utf8.count < HistoryStore.maximumOutputSize + 100)
    }

    @Test("Each run is a JSON file of its own, named to sort by end time")
    func fileNames() async throws {
        let folder = temporaryFolder()
        let store = HistoryStore(folder: folder)
        try await store.save(record("echo one", endedAt: 1_000))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names.count == 1)
        #expect(names.first?.hasPrefix("19700101T001640.000Z-") == true)
        #expect(names.first?.hasSuffix(".json") == true)
    }
}
