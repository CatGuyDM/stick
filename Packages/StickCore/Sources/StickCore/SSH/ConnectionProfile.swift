import Foundation

/// Where and as whom Stick connects: a cluster's login host, its SSH port and the
/// user's account name there.
public struct ConnectionProfile: Codable, Sendable, Hashable {
    /// The login host, such as `login.cluster.example.edu`.
    public var host: String
    /// The SSH port, 22 unless the cluster says otherwise.
    public var port: Int
    /// The account name on the cluster.
    public var username: String

    public init(host: String, port: Int = 22, username: String) {
        self.host = host
        self.port = port
        self.username = username
    }

    /// Whether the profile has everything a connection needs.
    public var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65535).contains(port)
    }
}
