/// How far a transfer has got.
public struct TransferProgress: Sendable, Hashable {
    /// Bytes moved so far.
    public let done: Int64
    /// Bytes to move in all, as known when the transfer started.
    public let total: Int64

    public init(done: Int64, total: Int64) {
        self.done = done
        self.total = total
    }

    /// The part done, from 0 to 1. An empty file is done from the start.
    public var fraction: Double {
        total > 0 ? min(1, Double(done) / Double(total)) : 1
    }
}

/// A file that reached the cluster.
public struct UploadResult: Sendable, Hashable {
    /// Where it went, as an absolute path.
    public let path: String
    /// How many bytes were sent.
    public let size: Int64
    /// The SHA-256 of the bytes sent, as the 64 lowercase hex digits `sha256sum` prints.
    public let sha256: String

    public init(path: String, size: Int64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}
