@preconcurrency import Citadel
import NIOCore

/// Why a connection or a command failed. `message` explains it for the screen.
public enum ConnectionError: Error, Equatable, Sendable {
    /// The server turned down the key for this account.
    case keyRefused(username: String, host: String)
    /// The server didn't answer in time.
    case timedOut(host: String)
    /// Stick couldn't connect: no network, a wrong host name or port, or nothing
    /// listening. `detail` is the network library's own description, for a bug report.
    case unreachable(host: String, detail: String)
    /// The connection dropped while a command was starting or running.
    case disconnected(host: String)
    /// The server wouldn't start the command.
    case commandRefused(host: String)
    /// The server wouldn't start SFTP, which Stick needs to move files.
    case noSFTP(host: String)
    /// The server's host key is in a form Stick can't check yet, such as a certificate.
    case uncheckableHostKey(host: String)
    /// The command ran and ended with a non-zero exit status.
    case commandFailed(exitCode: Int)

    /// One or two sentences for the screen.
    public var message: String {
        switch self {
        case .keyRefused(let username, let host):
            """
            \(host) turned down the key for \(username). Check the username, and that the key \
            is the one the cluster issued.
            """
        case .timedOut(let host):
            "\(host) didn’t answer in time. Check the network and try again."
        case .unreachable(let host, _):
            """
            Stick couldn’t connect to \(host). Check the network, the host name and port, and \
            whether the cluster needs a VPN.
            """
        case .disconnected(let host):
            """
            The connection to \(host) dropped, so the command may not have finished. Stick \
            reconnects the next time you run something.
            """
        case .commandRefused(let host):
            "\(host) wouldn’t start the command."
        case .noSFTP(let host):
            """
            \(host) wouldn’t start SFTP, so Stick can’t move files through it. Check the files \
            host on the Connection screen.
            """
        case .uncheckableHostKey(let host):
            "\(host) showed a host key Stick can’t check yet, such as a certificate, so Stick didn’t connect."
        case .commandFailed(let exitCode):
            "The command ended with exit status \(exitCode)."
        }
    }
}

extension ConnectionError {
    /// Explains an error from opening a connection. Errors that Stick already explains,
    /// `HostKeyError`, `KeyStoreError` and `ConnectionError`, pass through unchanged.
    static func fromConnecting(_ error: any Error, profile: ConnectionProfile) -> any Error {
        let host = HostKeyStore.normalized(profile.host)
        switch error {
        case is HostKeyError, is KeyStoreError, is ConnectionError:
            return error
        case let error as SSHClientError
            where error == .allAuthenticationOptionsFailed || error == .unsupportedPrivateKeyAuthentication:
            return ConnectionError.keyRefused(username: profile.username, host: host)
        case let error as ChannelError:
            if case .connectTimeout = error {
                return ConnectionError.timedOut(host: host)
            }
            return ConnectionError.unreachable(host: host, detail: String(describing: error))
        default:
            return ConnectionError.unreachable(host: host, detail: String(describing: error))
        }
    }

    /// Explains an error from running a command on an open connection.
    static func fromRunning(_ error: any Error, host: String) -> any Error {
        let host = HostKeyStore.normalized(host)
        switch error {
        case let failed as SSHClient.CommandFailed:
            return ConnectionError.commandFailed(exitCode: failed.exitCode)
        case CitadelError.channelFailure:
            return ConnectionError.commandRefused(host: host)
        case is ChannelError, CitadelError.channelCreationFailed, SSHClientError.channelCreationFailed:
            return ConnectionError.disconnected(host: host)
        default:
            return error
        }
    }
}
