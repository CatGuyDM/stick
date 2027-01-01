@preconcurrency import Citadel

/// Moves files to and from the cluster over SFTP, on one connection's session.
///
/// Give it the connection for the profile's files host: a cluster's transfer node, or
/// the login host when the cluster has none.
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
}
