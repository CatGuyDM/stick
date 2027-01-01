@preconcurrency import Citadel

/// Moves files to and from the cluster over SFTP, on one connection's session.
///
/// Give it the connection for the profile's files host: a cluster's transfer node, or
/// the login host when the cluster has none. Paths may be absolute, or relative to the
/// folder SFTP starts in, and `~` stands for that folder.
public struct FileService: Sendable {
    /// The session files move over.
    public let connection: ConnectionManager

    public init(connection: ConnectionManager) {
        self.connection = connection
    }

    /// The folder SFTP starts in, as an absolute path: the home folder on most servers.
    /// A quick check that files can move.
    ///
    /// Opens a session first when none is open, which asks for Face ID when the key is
    /// locked.
    ///
    /// - Throws: what `ConnectionManager.connect()` throws, `ConnectionError.noSFTP`
    ///   when the server won't start SFTP, and `ConnectionError.disconnected` when the
    ///   connection drops.
    public func homeFolder() async throws -> String {
        try await connection.withSFTP { sftp in
            try await sftp.getRealPath(atPath: ".")
        }
    }

    /// The folder at `path` and its entries. Links are followed, to tell what each
    /// one leads to.
    ///
    /// - Throws: `FileError` when the folder can't be listed, with `path` as given,
    ///   and otherwise what `homeFolder()` throws.
    public func list(_ path: String) async throws -> RemoteFolder {
        let request = RemotePath.sftpPath(path)
        return try await connection.withSFTP { sftp in
            do {
                let folder = try await sftp.getRealPath(atPath: request)
                let attributes = try await sftp.getAttributes(at: folder)
                guard FileMode.kind(attributes.permissions) == .folder else {
                    throw FileError.notAFolder(path: path)
                }
                let names = try await sftp.listDirectory(atPath: folder)
                var entries: [RemoteEntry] = []
                for component in names.flatMap(\.components) {
                    let name = component.filename
                    guard name != ".", name != ".." else { continue }
                    let entryPath = RemotePath.join(folder, name)
                    let isLink = FileMode.isLink(component.attributes.permissions)
                    var shown = component.attributes
                    if isLink {
                        // What the link leads to; nothing, when it leads nowhere.
                        shown = (try? await sftp.getAttributes(at: entryPath)) ?? SFTPFileAttributes()
                    }
                    entries.append(RemoteEntry(
                        name: name,
                        path: entryPath,
                        kind: FileMode.kind(shown.permissions),
                        isLink: isLink,
                        size: shown.size,
                        modified: shown.accessModificationTime?.modificationTime
                    ))
                }
                return RemoteFolder(path: folder, entries: entries)
            } catch {
                throw FileError.from(error, path: path)
            }
        }
    }
}
