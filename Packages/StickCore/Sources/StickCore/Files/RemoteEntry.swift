import Foundation

/// One entry in a folder on the cluster.
public struct RemoteEntry: Sendable, Hashable, Identifiable {
    /// What an entry is. For a link, what the link leads to.
    public enum Kind: Sendable, Hashable {
        case folder
        case file
        /// Anything else, such as a device, or a link that leads nowhere.
        case other
    }

    /// The entry's name in its folder.
    public let name: String
    /// The entry's absolute path.
    public let path: String
    /// What the entry is. For a link, what it leads to.
    public let kind: Kind
    /// Whether the entry is a symbolic link.
    public let isLink: Bool
    /// The size in bytes, when the server gave one. For a link, the size of what it leads to.
    public let size: UInt64?
    /// When the entry last changed, when the server gave it.
    public let modified: Date?

    public init(name: String, path: String, kind: Kind, isLink: Bool, size: UInt64?, modified: Date?) {
        self.name = name
        self.path = path
        self.kind = kind
        self.isLink = isLink
        self.size = size
        self.modified = modified
    }

    public var id: String { path }

    /// Whether the name starts with a dot, which hides an entry by convention.
    public var isHidden: Bool { name.hasPrefix(".") }
}

/// A folder on the cluster and its entries, as one listing found them.
public struct RemoteFolder: Sendable, Hashable {
    /// The folder's absolute path, with links resolved.
    public let path: String
    /// Everything in the folder except `.` and `..`, in the order the server gave.
    public let entries: [RemoteEntry]

    public init(path: String, entries: [RemoteEntry]) {
        self.path = path
        self.entries = entries
    }

    /// The entries in `order`, folders first. Hidden entries are left out unless
    /// `includingHidden` is true.
    public func sortedEntries(by order: RemoteSort, includingHidden: Bool = false) -> [RemoteEntry] {
        let shown = includingHidden ? entries : entries.filter { !$0.isHidden }
        return shown.sorted { first, second in
            let firstIsFolder = first.kind == .folder
            let secondIsFolder = second.kind == .folder
            if firstIsFolder != secondIsFolder {
                return firstIsFolder
            }
            if order == .newestFirst {
                let firstDate = first.modified ?? .distantPast
                let secondDate = second.modified ?? .distantPast
                if firstDate != secondDate {
                    return firstDate > secondDate
                }
            }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }
}

/// How to order a folder's entries. Folders always come first.
public enum RemoteSort: Sendable, Hashable, CaseIterable {
    /// By name, as Finder sorts names.
    case name
    /// Newest first, then by name.
    case newestFirst
}

/// Paths on the cluster: POSIX paths, whatever the phone's own file system does.
public enum RemotePath {
    /// `name` inside `folder`.
    public static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// The folder that holds `path`: `/` for `/` itself, and `.` for a relative path
    /// without a folder.
    public static func parent(of path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let slash = trimmed.lastIndex(of: "/") else { return "." }
        if slash == trimmed.startIndex {
            return "/"
        }
        return String(trimmed[..<slash])
    }

    /// The last part of `path`, such as `loss.png` for `/home/me/runs/loss.png`.
    public static func name(of path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    /// `path` as SFTP needs it. SFTP paths start in the home folder and SFTP doesn't
    /// read `~`, so `~` becomes `.` and `~/runs` becomes `runs`.
    public static func sftpPath(_ path: String) -> String {
        if path == "~" || path == "~/" {
            return "."
        }
        if path.hasPrefix("~/") {
            return String(path.dropFirst(2))
        }
        return path
    }
}

/// The type bits of a POSIX file mode, which SFTP sends in an entry's permissions.
enum FileMode {
    static let typeMask: UInt32 = 0o170000
    static let folder: UInt32 = 0o040000
    static let file: UInt32 = 0o100000
    static let link: UInt32 = 0o120000

    /// Whether `mode` is a symbolic link's.
    static func isLink(_ mode: UInt32?) -> Bool {
        guard let mode else { return false }
        return (mode & typeMask) == link
    }

    /// The kind of entry `mode` describes.
    static func kind(_ mode: UInt32?) -> RemoteEntry.Kind {
        guard let mode else { return .other }
        switch mode & typeMask {
        case Self.folder:
            return .folder
        case Self.file:
            return .file
        default:
            return .other
        }
    }
}
