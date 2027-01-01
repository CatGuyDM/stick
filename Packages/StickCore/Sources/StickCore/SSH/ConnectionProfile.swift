import Foundation

/// Where and as whom Stick connects: a cluster's login host, its SSH port, the user's
/// account name there and, for clusters that want files moved elsewhere, a files host.
public struct ConnectionProfile: Codable, Sendable, Hashable {
    /// The login host, such as `login.cluster.example.edu`. Blocks run here.
    public var host: String
    /// The SSH port, 22 unless the cluster says otherwise.
    public var port: Int
    /// The account name on the cluster.
    public var username: String
    /// The host that files move through, such as a cluster's transfer node
    /// (`xfer.cluster.example.edu`), reached with the same port, username and key as
    /// `host`. `nil` or blank means files go through `host`.
    public var filesHost: String?

    public init(host: String, port: Int = 22, username: String, filesHost: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.filesHost = filesHost
    }

    /// Whether the profile has everything a connection needs.
    public var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65535).contains(port)
    }

    /// The files host without surrounding spaces, when it is set and names another
    /// host than `host`; otherwise `nil`.
    public var separateFilesHost: String? {
        guard let filesHost else { return nil }
        let trimmed = filesHost.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, HostKeyStore.normalized(trimmed) != HostKeyStore.normalized(host) else {
            return nil
        }
        return trimmed
    }

    /// Where files move: the files host with this profile's port and username, or
    /// `host` when there is no separate files host.
    public var filesProfile: ConnectionProfile {
        ConnectionProfile(host: separateFilesHost ?? host, port: port, username: username)
    }
}
