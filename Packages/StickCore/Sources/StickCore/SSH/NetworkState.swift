/// What Stick tracks about the network: whether it's usable, and which interface
/// carries it, such as `en0` for Wi-Fi or `pdp_ip0` for cellular.
public struct NetworkState: Equatable, Sendable {
    /// Whether the network can carry traffic now.
    public var isUsable: Bool
    /// The interface traffic goes out on, or `nil` when there is none.
    public var interface: String?

    public init(isUsable: Bool, interface: String?) {
        self.isUsable = isUsable
        self.interface = interface
    }

    /// Whether moving to this state from `previous` ends open SSH sessions.
    ///
    /// A TCP connection doesn't survive the network going away, coming back, or moving
    /// to another interface. Stick then closes the session, so the next command opens a
    /// fresh one at once instead of waiting on a dead connection. The first reading,
    /// with no `previous`, changes nothing.
    public func endsSessions(after previous: NetworkState?) -> Bool {
        guard let previous else { return false }
        if isUsable != previous.isUsable {
            return true
        }
        return isUsable && interface != previous.interface
    }
}
