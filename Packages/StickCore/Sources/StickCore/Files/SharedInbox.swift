import Foundation

/// Files that other apps shared to Stick through the share sheet, waiting to be uploaded.
///
/// They sit in a folder that Stick and its share extension both reach, each in a folder
/// of its own, so two files with the same name never clash.
public struct SharedInbox: Sendable {
    /// The App Group that Stick and its share extension belong to. A fork signed by
    /// another team changes it, with the bundle identifiers and entitlements files.
    public static let appGroup = "group.io.github.CatGuyDM.Stick"

    /// The inbox's folder.
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// The inbox in the App Group's shared folder, or `nil` when the running app isn't
    /// signed into the group.
    public static func inAppGroup(_ identifier: String = appGroup) -> SharedInbox? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            return nil
        }
        return SharedInbox(folder: container.appending(path: "Inbox"))
    }

    /// Saves a copy of `file` under `name`, or under the file's own name, and returns the copy.
    @discardableResult
    public func save(copyOf file: URL, as name: String? = nil) throws -> URL {
        let holder = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        let copy = holder.appending(path: Self.safeName(name ?? file.lastPathComponent))
        do {
            try FileManager.default.copyItem(at: file, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: holder)
            throw error
        }
        return copy
    }

    /// The files waiting, oldest first. An inbox that doesn't exist yet is empty.
    public func files() -> [URL] {
        let manager = FileManager.default
        guard let holders = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else {
            return []
        }
        let waiting: [(file: URL, saved: Date)] = holders.compactMap { holder in
            guard let file = (try? manager.contentsOfDirectory(at: holder, includingPropertiesForKeys: nil))?.first else {
                return nil
            }
            let saved = (try? holder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            return (file, saved)
        }
        return waiting.sorted { $0.saved < $1.saved }.map(\.file)
    }

    /// Removes a waiting file, with the folder that holds it. Anything outside the inbox
    /// is left alone.
    public func remove(_ file: URL) {
        let holder = file.deletingLastPathComponent()
        guard holder.deletingLastPathComponent().standardizedFileURL.pathComponents
            == folder.standardizedFileURL.pathComponents
        else {
            return
        }
        try? FileManager.default.removeItem(at: holder)
    }

    /// A name for a file from another app: no slashes, and never empty.
    static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Shared file" : cleaned
    }
}
