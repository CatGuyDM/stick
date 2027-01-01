import Foundation
import StickCore
import Testing

/// A new folder on this Mac for one test: an inbox inside it, and room for files from
/// other apps beside it.
private struct Scratch {
    let root = URL.temporaryDirectory.appending(path: "SharedInboxTests-" + UUID().uuidString)

    var inbox: SharedInbox {
        SharedInbox(folder: root.appending(path: "Inbox"))
    }

    /// A file outside the inbox, as another app would hand it over.
    func file(named name: String, text: String) throws -> URL {
        let folder = root.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite("Files shared to Stick")
struct SharedInboxTests {
    @Test("An inbox that doesn't exist yet is empty")
    func emptyAtFirst() {
        let scratch = Scratch()
        #expect(scratch.inbox.files().isEmpty)
    }

    @Test("Saved files wait oldest first under their own names, even when the names are the same")
    func savesInOrder() async throws {
        let scratch = Scratch()
        defer { scratch.tearDown() }
        try scratch.inbox.save(copyOf: scratch.file(named: "tool.py", text: "one"))
        try await Task.sleep(for: .milliseconds(20))
        try scratch.inbox.save(copyOf: scratch.file(named: "tool.py", text: "two"))
        let waiting = scratch.inbox.files()
        #expect(waiting.map(\.lastPathComponent) == ["tool.py", "tool.py"])
        #expect(try waiting.map { try String(contentsOf: $0, encoding: .utf8) } == ["one", "two"])
    }

    @Test("A file saved under another name keeps that name, made safe")
    func savesUnderName() throws {
        let scratch = Scratch()
        defer { scratch.tearDown() }
        let source = try scratch.file(named: "8F3A.tmp", text: "x")
        #expect(try scratch.inbox.save(copyOf: source, as: "loss.png").lastPathComponent == "loss.png")
        #expect(try scratch.inbox.save(copyOf: source, as: "runs/loss.png").lastPathComponent == "runs-loss.png")
        #expect(try scratch.inbox.save(copyOf: source, as: "  ").lastPathComponent == "Shared file")
        #expect(scratch.inbox.files().count == 3)
    }

    @Test("Removing a file removes its folder, and nothing outside the inbox is touched")
    func removes() throws {
        let scratch = Scratch()
        defer { scratch.tearDown() }
        let outside = try scratch.file(named: "keep.txt", text: "keep")
        let saved = try scratch.inbox.save(copyOf: outside)
        scratch.inbox.remove(saved)
        #expect(scratch.inbox.files().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: saved.deletingLastPathComponent().path(percentEncoded: false)))
        scratch.inbox.remove(outside)
        #expect(FileManager.default.fileExists(atPath: outside.path(percentEncoded: false)))
    }
}
