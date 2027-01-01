/// What Stick tracks about the network: whether it's usable, which interface carries
/// it, such as `en0` for Wi-Fi or `pdp_ip0` for cellular, and what kind that interface is.
public struct NetworkState: Equatable, Sendable {
    /// The kinds of interface the Connection screen names.
    public enum Kind: Sendable {
        case wifi
        case cellular
        case ethernet
        /// A VPN tunnel, or an interface iOS doesn't put a name to.
        case other
    }

    /// Whether the network can carry traffic now.
    public var isUsable: Bool
    /// The interface traffic goes out on, or `nil` when there is none.
    public var interface: String?
    /// What kind of interface `interface` is, or `nil` when there is none.
    public var kind: Kind?

    public init(isUsable: Bool, interface: String?, kind: Kind? = nil) {
        self.isUsable = isUsable
        self.interface = interface
        self.kind = kind
    }

    /// The network as the Connection screen names it: Wi-Fi, Cellular, Ethernet or
    /// Other, or Offline when it can't carry traffic.
    public var label: String {
        guard isUsable else { return "Offline" }
        switch kind {
        case .wifi:
            return "Wi-Fi"
        case .cellular:
            return "Cellular"
        case .ethernet:
            return "Ethernet"
        case .other, nil:
            return "Other"
        }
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
