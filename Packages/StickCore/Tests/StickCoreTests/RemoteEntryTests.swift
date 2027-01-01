import Foundation
import StickCore
import Testing

/// An entry in a made-up folder, changed `seconds` after 1970.
private func entry(_ name: String, _ kind: RemoteEntry.Kind, modified seconds: TimeInterval) -> RemoteEntry {
    RemoteEntry(
        name: name,
        path: "/data/" + name,
        kind: kind,
        isLink: false,
        size: nil,
        modified: Date(timeIntervalSince1970: seconds)
    )
}

@Suite("Remote entries, paths and file messages")
struct RemoteEntryTests {
    @Test("By name, folders come first, then files as Finder sorts them, and hidden entries only when asked")
    func sortByName() {
        let folder = RemoteFolder(path: "/data", entries: [
            entry("b.txt", .file, modified: 3),
            entry("runs", .folder, modified: 1),
            entry("A.txt", .file, modified: 2),
            entry(".cache", .folder, modified: 4),
        ])
        #expect(folder.sortedEntries(by: .name).map(\.name) == ["runs", "A.txt", "b.txt"])
        let all = folder.sortedEntries(by: .name, includingHidden: true).map(\.name)
        #expect(all.count == 4)
        #expect(all.contains(".cache"))
    }

    @Test("Newest first keeps folders first, with the newest of each at the top")
    func sortNewestFirst() {
        let folder = RemoteFolder(path: "/data", entries: [
            entry("old.png", .file, modified: 1),
            entry("new.png", .file, modified: 5),
            entry("run-1", .folder, modified: 2),
            entry("run-2", .folder, modified: 3),
        ])
        #expect(folder.sortedEntries(by: .newestFirst).map(\.name) == ["run-2", "run-1", "new.png", "old.png"])
    }

    @Test("Paths join and climb like POSIX paths, and ~ starts in the home folder")
    func paths() {
        #expect(RemotePath.join("/home/testuser", "runs") == "/home/testuser/runs")
        #expect(RemotePath.join("/", "projects") == "/projects")
        #expect(RemotePath.parent(of: "/home/testuser/runs") == "/home/testuser")
        #expect(RemotePath.parent(of: "/home/testuser/runs/") == "/home/testuser")
        #expect(RemotePath.parent(of: "/projects") == "/")
        #expect(RemotePath.parent(of: "/") == "/")
        #expect(RemotePath.parent(of: "runs") == ".")
        #expect(RemotePath.name(of: "/home/testuser/runs/loss.png") == "loss.png")
        #expect(RemotePath.name(of: "/home/testuser/runs/") == "runs")
        #expect(RemotePath.name(of: "loss.png") == "loss.png")
        #expect(RemotePath.sftpPath("~") == ".")
        #expect(RemotePath.sftpPath("~/") == ".")
        #expect(RemotePath.sftpPath("~/runs") == "runs")
        #expect(RemotePath.sftpPath("/projects") == "/projects")
        #expect(RemotePath.sftpPath("~other") == "~other")
    }

    @Test("Each file message is one paragraph of whole sentences that names the path")
    func messages() {
        let path = "/data/runs"
        let errors: [FileError] = [
            .notFound(path: path),
            .permissionDenied(path: path),
            .notAFolder(path: path),
            .notAFile(path: path),
            .alreadyExists(path: path),
            .failed(path: path, detail: "Failure"),
            .failed(path: path, detail: "Disk quota exceeded."),
        ]
        for error in errors {
            #expect(!error.message.contains("\n"))
            #expect(!error.message.contains("  "))
            #expect(!error.message.contains(".."))
            #expect(error.message.hasSuffix("."))
            #expect(error.message.contains(path))
        }
    }
}
